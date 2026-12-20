import CoreBluetooth
import Foundation
import UserNotifications

enum UnlockError: LocalizedError {
    case bluetoothOff
    case bluetoothUnauthorized
    case bluetoothUnsupported
    case scanTimeout
    case connectFailed(String)
    case serviceNotFound
    case characteristicNotFound
    case seedTimeout
    case ackTimeout
    case handshakeRejected(String)
    case negotiationFailed(String)
    case openFailed(String)
    case invalidConfig(String)
    case aborted
    case busy

    var errorDescription: String? {
        switch self {
        case .bluetoothOff: return "请先开启蓝牙"
        case .bluetoothUnauthorized: return "蓝牙权限未授权，请在系统设置中允许本 App 使用蓝牙"
        case .bluetoothUnsupported: return "当前设备不支持蓝牙"
        case .scanTimeout: return "扫描蓝牙设备超时，请靠近门锁后重试"
        case .connectFailed(let reason): return "连接门锁失败：\(reason)"
        case .serviceNotFound: return "未找到目标蓝牙服务，请确认门锁已开启蓝牙广播"
        case .characteristicNotFound: return "未找到可读写的蓝牙特征"
        case .seedTimeout: return "读取蓝牙随机数超时"
        case .ackTimeout: return "未收到门锁响应，请确认门锁状态后再次尝试"
        case .handshakeRejected(let detail): return detail
        case .negotiationFailed(let detail): return detail
        case .openFailed(let detail): return detail
        case .invalidConfig(let detail): return detail
        case .aborted: return "已中断当前开锁流程"
        case .busy: return "正在开锁中，请稍候"
        }
    }

    var isScanTimeout: Bool {
        if case .scanTimeout = self { return true }
        return false
    }
}

/// 蓝牙开锁控制器。首页与快捷指令（AppIntents）共用同一个单例。
@MainActor
final class UnlockController: NSObject, ObservableObject {
    static let shared = UnlockController()

    @Published private(set) var isUnlocking = false
    @Published private(set) var statusMessage = ""
    @Published private(set) var statusIsError = false
    @Published private(set) var logs: [String] = []

    static let serviceUUIDs: [CBUUID] = [
        CBUUID(string: "0734594a-a8e7-4b1a-a6b1-cd5243059a57"),
        CBUUID(string: "14839ac4-7d7e-415c-9a42-167340cf2339")
    ]

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var lastPeripheralIdentifier: UUID?
    private var writeCharacteristic: CBCharacteristic?
    private var readCharacteristic: CBCharacteristic?

    private var currentDoor: DoorConfig?
    private var aborted = false
    private var seenAnyDevice = false
    private var discoveredCount = 0
    private var fallbackTask: Task<Void, Never>?
    private var timeoutTasks: [Task<Void, Never>] = []

    // 各阶段 continuation（resume 前先置 nil，保证只 resume 一次）
    private var stateContinuation: CheckedContinuation<Void, Error>?
    private var scanContinuation: CheckedContinuation<CBPeripheral, Error>?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var serviceContinuation: CheckedContinuation<CBService, Error>?
    private var characteristicContinuation: CheckedContinuation<Void, Error>?
    private var seedContinuation: CheckedContinuation<[UInt8], Error>?
    private var ackContinuation: CheckedContinuation<String, Error>?

    private override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - 对外接口

    /// 开锁（含自动重发逻辑）。成功返回提示文案，失败抛 UnlockError。
    @discardableResult
    func unlock(door: DoorConfig) async throws -> String {
        guard !isUnlocking else { throw UnlockError.busy }
        guard door.isValid else {
            throw UnlockError.invalidConfig("门禁参数不完整：请检查 MAC、Key 与蓝牙名称")
        }
        isUnlocking = true
        aborted = false
        statusIsError = false
        defer { isUnlocking = false }

        let retryEnabled = Settings.autoRetryUnlockEnabled
        var retriesLeft = retryEnabled ? Settings.autoRetryUnlockCount : 0
        var attempt = 0
        while true {
            attempt += 1
            do {
                let message = try await unlockOnce(door: door, attempt: attempt)
                setStatus(message, isError: false)
                cachePeripheral(for: door)
                sendSuccessNotification(door: door, message: message)
                return message
            } catch let error as UnlockError {
                if error.isScanTimeout, retriesLeft > 0, !aborted {
                    retriesLeft -= 1
                    log("[自动重发] 扫描超时，立即重试，剩余 \(retriesLeft) 次")
                    setStatus("扫描超时，正在自动重发（剩余 \(retriesLeft) 次）…", isError: false)
                    continue
                }
                setStatus(error.localizedDescription, isError: true)
                log("错误：\(error.localizedDescription)")
                throw error
            } catch {
                let message = error.localizedDescription
                setStatus(message, isError: true)
                throw error
            }
        }
    }

    func cancel() {
        guard isUnlocking else { return }
        aborted = true
        log("[中断] 用户请求中断当前开锁流程")
        failAllStages(with: UnlockError.aborted)
        cleanup()
    }

    func clearLogs() { logs = [] }

    var logsText: String { logs.joined(separator: "\n") }

    // MARK: - 单次开锁流程

    private func unlockOnce(door: DoorConfig, attempt: Int) async throws -> String {
        currentDoor = door
        seenAnyDevice = false
        discoveredCount = 0
        if attempt == 1 {
            setStatus("正在检查蓝牙…", isError: false)
            log("开始蓝牙开锁流程，门禁：\(door.displayName)")
        }
        defer { cleanup() }

        try await waitForBluetoothReady()
        try checkAborted()

        let target = try await findPeripheral(door: door)
        try checkAborted()
        peripheral = target
        lastPeripheralIdentifier = target.identifier
        target.delegate = self

        setStatus("正在连接门锁…", isError: false)
        try await connect(target)
        try checkAborted()
        log("蓝牙连接成功")

        setStatus("正在初始化蓝牙服务…", isError: false)
        let service = try await discoverService(target)
        try checkAborted()
        try await discoverCharacteristics(target, service: service)
        try checkAborted()
        guard let readChar = readCharacteristic, let writeChar = writeCharacteristic else {
            throw UnlockError.characteristicNotFound
        }

        // 订阅所有 notify/indicate 特征
        for characteristic in service.characteristics ?? []
        where characteristic.properties.contains(.notify) ||
              characteristic.properties.contains(.indicate) {
            target.setNotifyValue(true, for: characteristic)
            log("[通知] 已订阅 \(characteristic.uuid.uuidString)")
        }
        // 给订阅一点生效时间
        try await Task.sleep(nanoseconds: 300_000_000)
        try checkAborted()

        setStatus("正在读取随机数…", isError: false)
        let seed = try await readSeed(target, characteristic: readChar)
        try checkAborted()
        log("随机数：\(Hex.encode(seed))")

        guard let header = DoorValidator.headerBytes(fromMac: door.mac),
              let frame = LockProtocol.buildHandshakeCommand(
                seed: seed, headerBytes: header, productKey: door.key) else {
            throw UnlockError.invalidConfig("生成开锁指令失败，请检查 MAC 与 Key")
        }
        log("握手指令：\(Hex.encode(frame))")

        let writeType: CBCharacteristicWriteType =
            writeChar.properties.contains(.write) ? .withResponse : .withoutResponse
        target.writeValue(Data(frame), for: writeChar, type: writeType)
        setStatus("开锁指令已发送，等待门锁响应…", isError: false)

        let message = try await waitForAck()
        log(message)
        return message
    }

    private func checkAborted() throws {
        if aborted { throw UnlockError.aborted }
    }

    // MARK: 阶段实现

    private func waitForBluetoothReady() async throws {
        switch central.state {
        case .poweredOn:
            return
        case .poweredOff:
            throw UnlockError.bluetoothOff
        case .unauthorized:
            throw UnlockError.bluetoothUnauthorized
        case .unsupported:
            throw UnlockError.bluetoothUnsupported
        default:
            break
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stateContinuation = continuation
            scheduleTimeout(seconds: 5) { [weak self] in
                self?.resumeState(with: .failure(UnlockError.bluetoothOff))
            }
        }
    }

    private func findPeripheral(door: DoorConfig) async throws -> CBPeripheral {
        // 先试缓存的 peripheral UUID（对照小程序 lastDoorDeviceMap）
        if let cachedId = cachedPeripheralId(for: door),
           let cached = central.retrievePeripherals(withIdentifiers: [cachedId]).first {
            log("尝试使用缓存设备：\(cachedId.uuidString)")
            peripheral = cached
            cached.delegate = self
            do {
                try await connect(cached, timeout: 6)
                log("已直接连接缓存设备")
                // 已连接，后续 connect 阶段会直接成功
                return cached
            } catch {
                log("缓存设备连接失败，改走扫描")
                removeCachedPeripheral(for: door)
                central.cancelPeripheralConnection(cached)
                peripheral = nil
            }
        }

        let timeout = Settings.autoRetryUnlockEnabled
            ? TimeInterval(Settings.autoRetryUnlockTimeout) : 10
        setStatus("正在扫描门锁…", isError: false)
        log("[扫描] 开始，timeout=\(Int(timeout))s（服务过滤）")
        central.scanForPeripherals(withServices: Self.serviceUUIDs,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])

        // 约 2.5 秒没发现任何设备则全量扫描兜底（对照小程序 fallback）
        fallbackTask?.cancel()
        let fallbackDelay = max(0.5, min(2.5, timeout - 0.5))
        fallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(fallbackDelay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            await MainActor.run {
                guard self.scanContinuation != nil, !self.seenAnyDevice, !self.aborted else { return }
                self.log("[扫描] 未发现设备，尝试全量扫描")
                self.central.stopScan()
                self.central.scanForPeripherals(
                    withServices: nil,
                    options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            }
        }

        let found = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<CBPeripheral, Error>) in
            scanContinuation = continuation
            scheduleTimeout(seconds: timeout) { [weak self] in
                guard let self else { return }
                self.log("[扫描] 超时，已发现设备 \(self.discoveredCount) 个，未匹配到目标设备")
                self.resumeScan(with: .failure(UnlockError.scanTimeout))
            }
        }
        fallbackTask?.cancel()
        central.stopScan()
        log("找到设备：\(found.name ?? found.identifier.uuidString)")
        return found
    }

    private func connect(_ target: CBPeripheral, timeout: TimeInterval = 8) async throws {
        if target.state == .connected { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connectContinuation = continuation
            central.connect(target, options: nil)
            scheduleTimeout(seconds: timeout) { [weak self] in
                self?.resumeConnect(with: .failure(
                    UnlockError.connectFailed("连接超时")))
            }
        }
    }

    private func discoverService(_ target: CBPeripheral) async throws -> CBService {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<CBService, Error>) in
            serviceContinuation = continuation
            target.discoverServices(Self.serviceUUIDs)
            scheduleTimeout(seconds: 8) { [weak self] in
                self?.resumeService(with: .failure(UnlockError.serviceNotFound))
            }
        }
    }

    private func discoverCharacteristics(_ target: CBPeripheral, service: CBService) async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            characteristicContinuation = continuation
            target.discoverCharacteristics(nil, for: service)
            scheduleTimeout(seconds: 8) { [weak self] in
                self?.resumeCharacteristic(with: .failure(UnlockError.characteristicNotFound))
            }
        }
    }

    private func readSeed(_ target: CBPeripheral,
                          characteristic: CBCharacteristic) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<[UInt8], Error>) in
            seedContinuation = continuation
            target.readValue(for: characteristic)
            scheduleTimeout(seconds: 5) { [weak self] in
                self?.resumeSeed(with: .failure(UnlockError.seedTimeout))
            }
        }
    }

    private func waitForAck() async throws -> String {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<String, Error>) in
            ackContinuation = continuation
            scheduleTimeout(seconds: 15) { [weak self] in
                self?.resumeAck(with: .failure(UnlockError.ackTimeout))
            }
        }
    }

    // MARK: 扫描匹配（对照小程序 matchDevice）

    private func matches(peripheral: CBPeripheral,
                         advertisementData: [String: Any],
                         door: DoorConfig) -> Bool {
        let targetName = door.bluetoothName.uppercased()
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        let name = (peripheral.name ?? localName).uppercased()
        if !targetName.isEmpty, name == targetName || localName.uppercased() == targetName {
            log("匹配成功：蓝牙名称=\(targetName)")
            return true
        }
        let macHex = DoorValidator.compactMac(door.mac)
        let reversedMacHex = DoorValidator.reversedMacHex(door.mac)
        let nameAsciiHex = Hex.encode(Array(targetName.utf8))
        // 收集广播里所有 Data 字段（manufacturerData / serviceData 等）
        var blobs: [Data] = []
        if let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            blobs.append(manufacturer)
        }
        if let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            blobs.append(contentsOf: serviceData.values)
        }
        for blob in blobs {
            let hex = Hex.encode(blob)
            if !macHex.isEmpty, hex.contains(macHex) {
                log("匹配成功：广播包含目标 MAC")
                return true
            }
            if !reversedMacHex.isEmpty, hex.contains(reversedMacHex) {
                log("匹配成功：广播包含反序 MAC")
                return true
            }
            if !nameAsciiHex.isEmpty, hex.contains(nameAsciiHex) {
                log("匹配成功：广播包含蓝牙名称 ASCII")
                return true
            }
        }
        return false
    }

    // MARK: 通知回执解析（对照小程序 processBleNotification）

    private func handleNotification(_ data: Data) {
        let frame = [UInt8](data)
        guard frame.count >= 3, frame[0] == 0xa5 else {
            log("收到通知（非门锁帧）：\(Hex.encode(frame))")
            return
        }
        let command = frame[2]
        let type: UInt8? = frame.count >= 10 ? frame[9] : nil
        let tail = frame.last
        log("[通知解析] len=\(frame.count)B cmd=\(String(format: "%02X", command)) " +
            "type=\(type.map { String(format: "%02X", $0) } ?? "--")")

        if command == 0x04 {
            // 握手结果：帧长 > 12 字节视为成功
            if frame.count > 12 {
                resumeAck(with: .success("握手成功，等待门锁执行"))
            } else {
                var statusWord = "----"
                if frame.count >= 9 {
                    statusWord = String(format: "%02X%02X", frame[8], frame[7])
                }
                let hint = statusWord == "000B" ? "（密钥或 SN 可能不匹配，设备拒绝握手）" : ""
                resumeAck(with: .failure(UnlockError.handshakeRejected(
                    "握手失败，设备返回码 0x\(statusWord)\(hint)")))
            }
            return
        }
        if command == 0x08 {
            var codeWord = "----"
            if frame.count >= 3 {
                codeWord = String(format: "%02X%02X", frame[frame.count - 3], frame[frame.count - 2])
            }
            let hint = codeWord == "E36F" ? "（门锁拒绝协商，通常是密钥或授权信息不匹配）" : ""
            resumeAck(with: .failure(UnlockError.negotiationFailed(
                "通讯密钥协商失败，设备返回码 0x\(codeWord)\(hint)")))
            return
        }
        if type == 0x87, tail == 0x5a, let door = currentDoor {
            let result = LockProtocol.decodeOpenResult(frame: frame, productKey: door.key)
            if result.code == "00" || result.code == "02" {
                resumeAck(with: .success(result.message))
            } else {
                resumeAck(with: .failure(UnlockError.openFailed(result.message)))
            }
            return
        }
        // 0x89 通讯密钥片段 / 0x86 时间同步 / 0x82 黑名单同步：仅记录，不处理
        if let type, [0x89, 0x86, 0x82].contains(type) {
            log("设备下发同步片段 type=\(String(format: "%02X", type))，忽略")
        }
    }

    // MARK: continuation 恢复（只 resume 一次）

    private func resumeState(with result: Result<Void, Error>) {
        guard let continuation = stateContinuation else { return }
        stateContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeScan(with result: Result<CBPeripheral, Error>) {
        guard let continuation = scanContinuation else { return }
        scanContinuation = nil
        fallbackTask?.cancel()
        central.stopScan()
        continuation.resume(with: result)
    }

    private func resumeConnect(with result: Result<Void, Error>) {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeService(with result: Result<CBService, Error>) {
        guard let continuation = serviceContinuation else { return }
        serviceContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeCharacteristic(with result: Result<Void, Error>) {
        guard let continuation = characteristicContinuation else { return }
        characteristicContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeSeed(with result: Result<[UInt8], Error>) {
        guard let continuation = seedContinuation else { return }
        seedContinuation = nil
        continuation.resume(with: result)
    }

    private func resumeAck(with result: Result<String, Error>) {
        guard let continuation = ackContinuation else { return }
        ackContinuation = nil
        continuation.resume(with: result)
    }

    private func failAllStages(with error: Error) {
        resumeState(with: .failure(error))
        resumeScan(with: .failure(error))
        resumeConnect(with: .failure(error))
        resumeService(with: .failure(error))
        resumeCharacteristic(with: .failure(error))
        resumeSeed(with: .failure(error))
        resumeAck(with: .failure(error))
    }

    private func scheduleTimeout(seconds: TimeInterval, action: @escaping @MainActor () -> Void) {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            action()
        }
        timeoutTasks.append(task)
    }

    private func cleanup() {
        for task in timeoutTasks { task.cancel() }
        timeoutTasks = []
        fallbackTask?.cancel()
        fallbackTask = nil
        central.stopScan()
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        writeCharacteristic = nil
        readCharacteristic = nil
    }

    // MARK: 缓存设备 UUID（lastDoorDeviceMap）

    private func cacheKey(for door: DoorConfig) -> String {
        "id:\(door.id)"
    }

    private func cachedPeripheralId(for door: DoorConfig) -> UUID? {
        let map = UserDefaults.standard.dictionary(forKey: "lastDoorDeviceMap") as? [String: String]
        guard let raw = map?[cacheKey(for: door)] else { return nil }
        return UUID(uuidString: raw)
    }

    private func cachePeripheral(for door: DoorConfig) {
        guard let identifier = lastPeripheralIdentifier else { return }
        var map = (UserDefaults.standard.dictionary(forKey: "lastDoorDeviceMap") as? [String: String]) ?? [:]
        map[cacheKey(for: door)] = identifier.uuidString
        UserDefaults.standard.set(map, forKey: "lastDoorDeviceMap")
    }

    private func removeCachedPeripheral(for door: DoorConfig) {
        var map = (UserDefaults.standard.dictionary(forKey: "lastDoorDeviceMap") as? [String: String]) ?? [:]
        map.removeValue(forKey: cacheKey(for: door))
        UserDefaults.standard.set(map, forKey: "lastDoorDeviceMap")
    }

    // MARK: 状态 / 日志 / 通知

    private func setStatus(_ message: String, isError: Bool) {
        statusMessage = message
        statusIsError = isError
    }

    func log(_ message: String) {
        guard Settings.logEnabled else { return }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        logs.append("\(formatter.string(from: Date())) \(message)")
        if logs.count > 80 { logs.removeFirst(logs.count - 80) }
    }

    private func sendSuccessNotification(door: DoorConfig, message: String) {
        guard Settings.unlockNotifyEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = "开锁成功"
        content.body = "\(door.displayName)：\(message)"
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    static func requestNotificationAuthorization() {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}

// MARK: - CBCentralManagerDelegate

extension UnlockController: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch state {
            case .poweredOn:
                self.resumeState(with: .success(()))
            case .poweredOff:
                self.resumeState(with: .failure(UnlockError.bluetoothOff))
            case .unauthorized:
                self.resumeState(with: .failure(UnlockError.bluetoothUnauthorized))
            case .unsupported:
                self.resumeState(with: .failure(UnlockError.bluetoothUnsupported))
            default:
                break
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        Task { @MainActor [weak self] in
            guard let self, self.scanContinuation != nil, let door = self.currentDoor else { return }
            self.seenAnyDevice = true
            self.discoveredCount += 1
            let name = peripheral.name ??
                (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "未知"
            self.log("发现设备：\(name) | RSSI=\(RSSI.intValue)")
            if self.matches(peripheral: peripheral, advertisementData: advertisementData, door: door) {
                self.resumeScan(with: .success(peripheral))
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didConnect peripheral: CBPeripheral) {
        Task { @MainActor [weak self] in
            self?.resumeConnect(with: .success(()))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        let reason = error?.localizedDescription ?? "未知错误"
        Task { @MainActor [weak self] in
            self?.resumeConnect(with: .failure(UnlockError.connectFailed(reason)))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.isUnlocking else { return }
            // 开锁流程中途断开：让等待中的阶段失败（已完成的阶段 continuation 为 nil，不受影响）
            let reason = error?.localizedDescription ?? "连接已断开"
            self.resumeConnect(with: .failure(UnlockError.connectFailed(reason)))
            self.resumeSeed(with: .failure(UnlockError.connectFailed(reason)))
            self.resumeAck(with: .failure(UnlockError.connectFailed(reason)))
        }
    }
}

// MARK: - CBPeripheralDelegate

extension UnlockController: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        let errorDescription = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errorDescription {
                self.resumeService(with: .failure(
                    UnlockError.connectFailed("查询蓝牙服务失败：\(errorDescription)")))
                return
            }
            let matched = services.first { service in
                Self.serviceUUIDs.contains {
                    $0.uuidString.lowercased() == service.uuid.uuidString.lowercased()
                }
            }
            if let matched {
                self.log("[服务] 命中服务 \(matched.uuid.uuidString)")
                self.resumeService(with: .success(matched))
            } else {
                self.resumeService(with: .failure(UnlockError.serviceNotFound))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        let characteristics = service.characteristics ?? []
        let errorDescription = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let errorDescription {
                self.resumeCharacteristic(with: .failure(
                    UnlockError.connectFailed("查询蓝牙特征失败：\(errorDescription)")))
                return
            }
            self.readCharacteristic = characteristics.first { $0.properties.contains(.read) }
            self.writeCharacteristic = characteristics.first {
                $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse)
            }
            let notifyCount = characteristics.filter {
                $0.properties.contains(.notify) || $0.properties.contains(.indicate)
            }.count
            self.log("[特征] 总数=\(characteristics.count) " +
                     "read=\(self.readCharacteristic?.uuid.uuidString ?? "-") " +
                     "write=\(self.writeCharacteristic?.uuid.uuidString ?? "-") " +
                     "notifyCount=\(notifyCount)")
            if self.readCharacteristic == nil || self.writeCharacteristic == nil {
                self.resumeCharacteristic(with: .failure(UnlockError.characteristicNotFound))
            } else {
                self.resumeCharacteristic(with: .success(()))
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        let value = characteristic.value
        let errorDescription = error?.localizedDescription
        let isReadCharacteristic = characteristic.properties.contains(.read)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.seedContinuation != nil {
                if let errorDescription {
                    self.resumeSeed(with: .failure(
                        UnlockError.connectFailed("读取随机数失败：\(errorDescription)")))
                } else if let value, !value.isEmpty {
                    self.resumeSeed(with: .success([UInt8](value)))
                }
                return
            }
            _ = isReadCharacteristic
            if let value, !value.isEmpty {
                self.handleNotification(value)
            }
        }
    }
}
