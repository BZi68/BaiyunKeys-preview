import CommonCrypto
import Foundation

// MARK: - Hex 工具

enum Hex {
    static func encode(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func encode(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    static func decode(_ hex: String) -> [UInt8]? {
        let clean = hex.uppercased().filter { $0.isHexDigit }
        guard clean.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(clean.count / 2)
        var index = clean.startIndex
        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            guard let byte = UInt8(clean[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }
}

// MARK: - DES 单块（ECB / NoPadding，key 取前 8 字节，对照小程序 des.js）

enum DES {
    /// 加密一个 8 字节块。keyHex 至少 16 位 hex，取前 16 位（8 字节）。
    static func encryptBlock(keyHex: String, data: [UInt8]) -> [UInt8]? {
        crypt(operation: CCOperation(kCCEncrypt), keyHex: keyHex, data: data)
    }

    static func decryptBlock(keyHex: String, data: [UInt8]) -> [UInt8]? {
        crypt(operation: CCOperation(kCCDecrypt), keyHex: keyHex, data: data)
    }

    private static func crypt(operation: CCOperation, keyHex: String, data: [UInt8]) -> [UInt8]? {
        let cleanKey = keyHex.uppercased().filter { $0.isHexDigit }
        guard cleanKey.count >= 16, data.count == kCCBlockSizeDES,
              let keyBytes = Hex.decode(String(cleanKey.prefix(16))),
              keyBytes.count == kCCKeySizeDES else {
            return nil
        }
        var output = [UInt8](repeating: 0, count: kCCBlockSizeDES)
        var outputLength = 0
        let status = keyBytes.withUnsafeBufferPointer { keyBuffer in
            data.withUnsafeBufferPointer { dataBuffer in
                CCCrypt(operation,
                        CCAlgorithm(kCCAlgorithmDES),
                        CCOptions(kCCOptionECBMode),
                        keyBuffer.baseAddress, kCCKeySizeDES,
                        nil,
                        dataBuffer.baseAddress, data.count,
                        &output, output.count,
                        &outputLength)
            }
        }
        guard status == kCCSuccess, outputLength == kCCBlockSizeDES else { return nil }
        return output
    }
}

// MARK: - 蓝牙开锁协议（对照小程序 utils/bleProtocol.js）

enum LockProtocol {
    /// 构建握手/开锁指令。
    /// - seed: 从门锁读到的随机数（全部字节参与求和，前 4 字节进加密块）
    /// - headerBytes: MAC 后 4 字节
    /// - productKey: 门禁 Key（全部字节参与求和，DES 用前 8 字节）
    static func buildHandshakeCommand(seed: [UInt8], headerBytes: [UInt8],
                                      productKey: String) -> [UInt8]? {
        guard seed.count >= 4, headerBytes.count == 4,
              let keyBytes = Hex.decode(DoorValidator.sanitizeKey(productKey)) else {
            return nil
        }
        var sum = 0
        for byte in seed { sum += Int(byte) }
        for byte in keyBytes { sum += Int(byte) }
        let temp: [UInt8] = [UInt8(sum & 0xff), UInt8((sum >> 8) & 0xff),
                             seed[0], seed[1], seed[2], seed[3], 0, 0]
        guard let encrypted = DES.encryptBlock(keyHex: productKey, data: temp) else {
            return nil
        }
        var frame: [UInt8] = [0xa5, 0x14, 0x05]
        frame.append(contentsOf: headerBytes)
        frame.append(contentsOf: [0x00, 0x01, 0x07])
        frame.append(contentsOf: encrypted)
        frame.append(contentsOf: [0x00, 0x5a])
        let checksum = frame.reduce(0) { $0 + Int($1) }
        frame[frame.count - 2] = UInt8((~(checksum & 0xff) + 256) & 0xff)
        return frame
    }

    /// 解析开门结果回执（type 0x87），对照 decodeOpenResult。
    /// 返回 (状态码 hex, 提示文案)
    static func decodeOpenResult(frame: [UInt8], productKey: String) -> (code: String, message: String) {
        // hex substr(20, 16) => 字节 [10..<18]
        guard frame.count >= 18 else {
            return ("FF", "数据长度不足，无法解析回执")
        }
        let body = Array(frame[10..<18])
        guard let decrypted = DES.decryptBlock(keyHex: productKey, data: body) else {
            return ("FF", "回执解密失败")
        }
        // decrypted hex substr(4, 2) => 字节 [2]
        let status = String(format: "%02X", decrypted[2])
        switch status {
        case "00": return (status, "开门成功")
        case "02": return (status, "门已打开")
        default: return (status, "开门失败，密码无效")
        }
    }
}
