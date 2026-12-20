import Foundation

// MARK: - 门禁配置模型（存储格式与小程序/旧版一致）

struct DoorConfig: Codable, Identifiable, Equatable, Hashable {
var id: String
var doorName: String
var mac: String
var key: String
var bluetoothName: String
var logEnabled: Bool

init(id: String = DoorConfig.generateId(),
doorName: String = "",
mac: String = "",
key: String = "",
bluetoothName: String = "",
logEnabled: Bool = false) {
self.id = id
self.doorName = doorName.trimmingCharacters(in:.whitespacesAndNewlines)
self.mac = DoorValidator.sanitizeMac(mac)
self.key = DoorValidator.sanitizeKey(key)
self.bluetoothName = DoorValidator.sanitizeBluetoothName(bluetoothName)
self.logEnabled = logEnabled
}

static func generateId() -> String {
"door_\(String(Int(Date().timeIntervalSince1970 * 1000), radix: 36))_\(String(UUID().uuidString.prefix(6)).lowercased())"
}

var displayName: String {
let name = doorName.trimmingCharacters(in:.whitespacesAndNewlines)
if !name.isEmpty { return name}
if !bluetoothName.isEmpty { return bluetoothName}
return "未命名门禁"
}

var isValid: Bool {
DoorValidator.isValidMac(mac) && DoorValidator.isValidKey(key) && !bluetoothName.isEmpty
}

/// 归一化（去空格、转大写、过滤非法字符），返回新值
func normalized() -> DoorConfig {
DoorConfig(id: id, doorName: doorName, mac: mac, key: key,
bluetoothName: bluetoothName, logEnabled: logEnabled)
}

// 兼容旧数据里缺字段的情况
init(from decoder: Decoder) throws {
let c = try decoder.container(keyedBy: CodingKeys.self)
id = (try? c.decode(String.self, forKey:.id)) ?? DoorConfig.generateId()
doorName = ((try? c.decode(String.self, forKey:.doorName)) ?? "")
.trimmingCharacters(in:.whitespacesAndNewlines)
mac = DoorValidator.sanitizeMac((try? c.decode(String.self, forKey:.mac)) ?? "")
key = DoorValidator.sanitizeKey((try? c.decode(String.self, forKey:.key)) ?? "")
bluetoothName = DoorValidator.sanitizeBluetoothName(
(try? c.decode(String.self, forKey:.bluetoothName)) ?? "")
logEnabled = (try? c.decode(Bool.self, forKey:.logEnabled)) ?? false
}
}

private struct DoorConfigState: Codable {
var version: Int
var currentId: String?
var items: [DoorConfig]
}

// MARK: - 校验与清洗（对照小程序 lockBiz.js / configView.js）

enum DoorValidator {
static func sanitizeMac(_ value: String) -> String {
value.uppercased().filter { $0.isHexDigit || $0 == ":"}
}

static func isValidMac(_ value: String) -> Bool {
let parts = value.trimmingCharacters(in:.whitespaces).uppercased()
.split(separator: ":", omittingEmptySubsequences: false)
guard parts.count == 6 else { return false}
return parts.allSatisfy { $0.count == 2 && $0.allSatisfy { $0.isHexDigit}}
}

static func sanitizeKey(_ value: String) -> String {
value.uppercased().filter { $0.isHexDigit}
}

static func isValidKey(_ value: String) -> Bool {
let clean = sanitizeKey(value)
return clean.count >= 16 && clean.count <= 32 && clean.count % 2 == 0
}

static func sanitizeBluetoothName(_ value: String) -> String {
value.uppercased().filter { $0.isLetter || $0.isNumber}
.filter { $0.isASCII}
}

/// MAC 后 4 字节（握手帧 header），对照 deriveHeaderFromMac
static func headerBytes(fromMac mac: String) -> [UInt8]? {
let compact = mac.uppercased().filter { $0.isHexDigit}
guard compact.count == 12, let bytes = Hex.decode(compact) else { return nil}
return Array(bytes.suffix(4))
}

static func compactMac(_ mac: String) -> String {
mac.uppercased().filter { $0.isHexDigit}
}

static func reversedMacHex(_ mac: String) -> String {
let compact = compactMac(mac)
var pairs: [String] = []
var idx = compact.endIndex
while idx > compact.startIndex {
let prev = compact.index(idx, offsetBy: -2)
pairs.append(String(compact[prev..<idx]))
idx = prev
}
return pairs.joined()
}
}

// MARK: - 打码显示（对照小程序首页 mask 逻辑的简化版）

enum Masking {
static func maskMiddle(_ raw: String, prefix: Int, suffix: Int) -> String {
let value = raw.trimmingCharacters(in:.whitespaces)
if value.isEmpty { return "未填写"}
if value.count <= prefix + suffix { return String(repeating: "＊", count: max(4, value.count))}
return "\(value.prefix(prefix))＊＊＊＊\(value.suffix(suffix))"
}

static func maskMac(_ raw: String) -> String {
let parts = raw.uppercased().split(separator: ":")
guard parts.count == 6 else { return maskMiddle(raw, prefix: 2, suffix: 2)}
return "\(parts[0]):＊＊:＊＊:＊＊:＊＊:\(parts[5])"
}

static func maskName(_ raw: String) -> String {
let value = raw.trimmingCharacters(in:.whitespaces)
if value.isEmpty { return "未命名门禁"}
if value.count <= 2 { return "\(value.prefix(1))＊"}
return "\(value.prefix(2))＊＊＊＊\(value.suffix(2))"
}
}

// MARK: - 存储（UserDefaults key 与旧版一致）

@MainActor
final class DoorStore: ObservableObject {
static let shared = DoorStore()

@Published private(set) var items: [DoorConfig] = []
@Published private(set) var currentId: String?

private let defaults = UserDefaults.standard
private let storageKey = "doorConfig"

private init() { load()}

var current: DoorConfig? {
if let currentId, let found = items.first(where: { $0.id == currentId}) {
return found
}
return items.first
}

func load() {
var state: DoorConfigState?
if let data = defaults.data(forKey: storageKey) {
state = try? JSONDecoder().decode(DoorConfigState.self, from: data)
} else if let string = defaults.string(forKey: storageKey),
let data = string.data(using:.utf8) {
state = try? JSONDecoder().decode(DoorConfigState.self, from: data)
}
if let state {
items = state.items.filter { DoorValidator.isValidMac($0.mac) && DoorValidator.isValidKey($0.key)}
if let cid = state.currentId, items.contains(where: { $0.id == cid}) {
currentId = cid
} else {
currentId = items.first?.id
}
} else {
items = []
currentId = nil
}
}

private func persist() {
let state = DoorConfigState(version: 2, currentId: currentId, items: items)
if let data = try? JSONEncoder().encode(state) {
defaults.set(data, forKey: storageKey)
}
}

/// 保存（新增或更新），并设为当前。返回保存后的配置。
@discardableResult
func save(_ config: DoorConfig) -> DoorConfig {
let normalized = config.normalized()
if let index = items.firstIndex(where: { $0.id == normalized.id}) {
items[index] = normalized
} else {
items.append(normalized)
}
currentId = normalized.id
persist()
return normalized
}

func delete(id: String) {
items.removeAll { $0.id == id}
if currentId == id { currentId = items.first?.id}
persist()
}

func setActive(id: String) {
guard items.contains(where: { $0.id == id}) else { return}
currentId = id
persist()
}

func existsSameName(_ name: String, excludingId: String?) -> Bool {
let trimmed = name.trimmingCharacters(in:.whitespaces)
return items.contains {
$0.id != excludingId &&
$0.doorName.trimmingCharacters(in:.whitespaces) == trimmed
}
}

/// 批量导入（自动获取/备份/抓包共用），按名称+MAC+Key+蓝牙名去重。
/// 返回 (新导入, 重复数)
func importDoors(_ configs: [DoorConfig]) -> (imported: [DoorConfig], duplicates: Int) {
var imported: [DoorConfig] = []
var duplicates = 0
for config in configs {
let normalized = config.normalized()
guard normalized.isValid else { continue}
let duplicate = items.contains {
$0.doorName == normalized.doorName && $0.mac == normalized.mac &&
$0.key == normalized.key && $0.bluetoothName == normalized.bluetoothName
}
if duplicate {
duplicates += 1
continue
}
var toSave = normalized
toSave.id = DoorConfig.generateId()
items.append(toSave)
imported.append(toSave)
}
if let first = imported.first {
currentId = first.id
}
if !imported.isEmpty { persist()}
return (imported, duplicates)
}
}

// MARK: - 设置（UserDefaults keys 沿用旧版）

enum Settings {
private static var defaults: UserDefaults {.standard}

static var quickUnlockEnabled: Bool { defaults.bool(forKey: "quickUnlockEnabled")}
static var autoRetryUnlockEnabled: Bool { defaults.bool(forKey: "autoRetryUnlockEnabled")}
static var unlockNotifyEnabled: Bool { defaults.bool(forKey: "unlockNotifyEnabled")}
static var logEnabled: Bool { defaults.bool(forKey: "doorLogEnabled")}

static var autoRetryUnlockCount: Int {
let value = defaults.integer(forKey: "autoRetryUnlockCount")
return value == 0 ? 8 : min(99, max(1, value))
}

static var autoRetryUnlockTimeout: Int {
let value = defaults.integer(forKey: "autoRetryUnlockTimeout")
return value == 0 ? 10 : min(60, max(3, value))
}
}

// MARK: - 备份文本 / 分享链接（格式与小程序一致）

enum BackupCodec {
static func copyPayload(for config: DoorConfig) -> String {
let name = config.doorName.isEmpty ? "未命名" : config.doorName
let mac = config.mac.isEmpty ? "缺失" : config.mac
let key = config.key.isEmpty ? "缺失" : config.key
let bluetooth = config.bluetoothName.isEmpty ? "缺失" : config.bluetoothName
return "门禁名称：\(name)\nMAC：\(mac)\nKey：\(key)\n蓝牙名称：\(bluetooth)"
}

static func copyPayloadList(_ configs: [DoorConfig]) -> String {
if configs.count == 1 { return copyPayload(for: configs[0])}
return configs.enumerated().map { index, config in
"\n\(copyPayload(for: config))"
}.joined(separator: "\n\n")
}

static func parseBackupText(_ text: String) -> [DoorConfig] {
var blocks: [(name: String, mac: String, key: String, bluetooth: String)] = []
var current = (name: "", mac: "", key: "", bluetooth: "")
func pushIfNeeded() {
if !current.name.isEmpty || !current.mac.isEmpty ||
!current.key.isEmpty || !current.bluetooth.isEmpty {
blocks.append(current)
current = ("", "", "", "")
}
}
for rawLine in text.components(separatedBy:.newlines) {
let line = rawLine.trimmingCharacters(in:.whitespaces)
if line.isEmpty { continue}
if line.hasPrefix("【门禁") { pushIfNeeded(); continue}
if let value = valueAfterLabel(line, labels: ["门禁名称"]) {
current.name = value
} else if let value = valueAfterLabel(line, labels: ["MAC"]) {
current.mac = value
} else if let value = valueAfterLabel(line, labels: ["Key", "KEY"]) {
current.key = value
} else if let value = valueAfterLabel(line, labels: ["蓝牙名称"]) {
current.bluetooth = value
}
}
pushIfNeeded()
return blocks.compactMap { block in
let config = DoorConfig(doorName: block.name.isEmpty ? "导入门禁" : block.name,
mac: block.mac, key: block.key,
bluetoothName: block.bluetooth)
return config.isValid ? config : nil
}
}

private static func valueAfterLabel(_ line: String, labels: [String]) -> String? {
for label in labels {
for separator in ["：", ":"] {
let prefix = label + separator
if line.lowercased().hasPrefix(prefix.lowercased()) {
return String(line.dropFirst(prefix.count))
.trimmingCharacters(in:.whitespaces)
}
}
}
return nil
}

// MARK: 分享链接 baiyunkeys://door?sharedDoor=<urlencoded JSON {v,n,m,k,b,exp}>

static func shareURL(for config: DoorConfig) -> URL? {
let expireAt = Int((Date().timeIntervalSince1970 + 24 * 3600) * 1000)
let payload: [String: Any] = [
"v": 1,
"n": config.doorName,
"m": config.mac,
"k": config.key,
"b": config.bluetoothName,
"exp": expireAt
]
guard let data = try? JSONSerialization.data(withJSONObject: payload),
let json = String(data: data, encoding:.utf8),
let encoded = json.addingPercentEncoding(withAllowedCharacters:.alphanumerics) else {
return nil
}
return URL(string: "baiyunkeys://door?sharedDoor=\(encoded)&sharedDoorExp=\(expireAt)")
}

enum ShareParseResult {
case success(DoorConfig)
case expired
case invalid
}

static func parseShareURL(_ url: URL) -> ShareParseResult {
guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
let raw = components.queryItems?.first(where: { $0.name == "sharedDoor"})?.value,
let data = raw.data(using:.utf8),
let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
(object["v"] as? Int) == 1 else {
return .invalid
}
let expFromQuery = components.queryItems?
.first(where: { $0.name == "sharedDoorExp"})?.value.flatMap(Double.init)
let expFromPayload = (object["exp"] as? NSNumber)?.doubleValue
guard let expireAt = expFromQuery ?? expFromPayload, expireAt > 0 else {
return .invalid
}
if Date().timeIntervalSince1970 * 1000 >= expireAt {
return .expired
}
let config = DoorConfig(
doorName: (object["n"] as? String) ?? "",
mac: (object["m"] as? String) ?? "",
key: (object["k"] as? String) ?? "",
bluetoothName: (object["b"] as? String) ?? "")
return config.isValid ? .success(config) : .invalid
}
}
