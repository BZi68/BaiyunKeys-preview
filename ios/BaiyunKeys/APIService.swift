import Foundation
import UIKit

enum APIError: LocalizedError {
    case message(String)
    case http(Int)
    case invalidResponse(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .http(let code): return "请求失败：HTTP \(code)"
        case .invalidResponse(let text): return text
        }
    }
}

/// 平安白云接口（对照小程序 utils/api.js）+ 短信登录 + 抓包凭据导入（best-effort）。
enum APIService {
    private static let baseURL = "https://www.pinganbaiyun.cn"
    private static let miniProgramBaseURL = "https://xcx.pinganbaiyun.cn"

    // MARK: - 通用请求

    private static func postJSON(urlString: String,
                                 body: [String: Any],
                                 headers: [String: String] = [:]) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else {
            throw APIError.invalidResponse("接口地址无效")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("zh-Hans-US;q=1, en-US;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("keep-alive", forHTTPHeaderField: "Connection")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            throw APIError.http(http.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw APIError.invalidResponse("返回数据解析失败：\(preview)")
        }
        return object
    }

    private static func stringValue(_ value: Any?) -> String {
        switch value {
        case let string as String: return string
        case let number as NSNumber: return number.stringValue
        default: return ""
        }
    }

    // MARK: - 登录 payload（对照 api.js buildLoginPayload）

    private static func deviceModelIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let mirror = Mirror(reflecting: systemInfo.machine)
        let identifier = mirror.children.reduce(into: "") { result, element in
            if let value = element.value as? Int8, value != 0 {
                result.append(Character(UnicodeScalar(UInt8(value))))
            }
        }
        return identifier.isEmpty ? "iPhone15,3" : identifier
    }

    static func buildLoginPayload(phone: String, idcardNo: String,
                                  verifyCode: String? = nil) -> [String: Any] {
        let trimmedPhone = phone.trimmingCharacters(in: .whitespaces)
        var payload: [String: Any] = [
            "sex": 0,
            "idcardNo": idcardNo,
            "deviceInfo": [
                "osVersion": UIDevice.current.systemVersion,
                "wifiMac": "02:00:00:00:00:00",
                "brand": "Apple",
                "os": 0,
                "udid": UIDevice.current.identifierForVendor?.uuidString
                    ?? "2E382B94-EE0D-4918-9B9D-DDBE42E3E429",
                "appVersion": "1.3.6",
                "imsi": "46015",
                "model": deviceModelIdentifier()
            ],
            "faceUploadCount": 0,
            "isreal": 0,
            "age": 0,
            "appVersion": "1.3.6",
            "phone": trimmedPhone.isEmpty ? "17777777777" : trimmedPhone
        ]
        if let verifyCode, !verifyCode.isEmpty {
            // 短信登录字段名未经证实，best-effort 多带几个常见字段名
            payload["verifyCode"] = verifyCode
            payload["smsCode"] = verifyCode
            payload["code"] = verifyCode
        }
        return payload
    }

    // MARK: - 身份证自动获取

    static func login(phone: String, idcardNo: String,
                      verifyCode: String? = nil) async throws -> Keychain.Session {
        let payload = buildLoginPayload(phone: phone, idcardNo: idcardNo,
                                        verifyCode: verifyCode)
        let response = try await postJSON(
            urlString: "\(baseURL)/baiyunuser/account/login/v1", body: payload)
        let state = response["state"] as? Bool ?? false
        let code = stringValue(response["code"])
        guard state, code == "0000" else {
            let msg = stringValue(response["msg"])
            throw APIError.message(msg.isEmpty ? "登录失败" : msg)
        }
        let token = stringValue(response["extension"])
        let obj = response["obj"] as? [String: Any]
        let loginUser = stringValue(obj?["id"])
        guard !token.isEmpty, !loginUser.isEmpty else {
            throw APIError.invalidResponse("登录返回数据缺失，请稍后重试")
        }
        let session = Keychain.Session(
            token: token, loginUser: loginUser,
            phone: payload["phone"] as? String ?? phone)
        Keychain.saveSession(session)
        return session
    }

    static func fetchEntranceGuardList(session: Keychain.Session) async throws -> [DoorConfig] {
        let response = try await postJSON(
            urlString: "\(baseURL)/baiyunuser/entranceguard/getList",
            body: ["pageNum": 0, "pages": 0, "pageSize": 0],
            headers: ["TOKEN": session.token, "LOGIN_USER": session.loginUser])
        let items = collectEntranceGuardItems(response)
        if items.isEmpty {
            // 与小程序 parseEntranceGuardResponse 一致：state 成功但 obj 为空 => 空列表
            let state = response["state"] as? Bool ?? false
            let code = stringValue(response["code"])
            if state, code == "0000" { return [] }
            let msg = stringValue(response["msg"])
            throw APIError.message(msg.isEmpty ? "获取门禁列表失败" : msg)
        }
        return items.compactMap { normalizeFetchedItem($0) }
    }

    /// 身份证方式一键获取：登录 -> 列表（会话存 Keychain，可在配置页一键重新获取/退出清除）
    static func fetchDoorsByIdCard(phone: String, idcardNo: String) async throws -> [DoorConfig] {
        let session = try await login(phone: phone, idcardNo: idcardNo)
        let doors = try await fetchEntranceGuardList(session: session)
        if doors.isEmpty { throw APIError.message("未获取到门禁信息") }
        return doors
    }

    static func logout(session: Keychain.Session) async {
        _ = try? await postJSON(
            urlString: "\(baseURL)/baiyunuser/account/loginOut",
            body: ["phone": session.phone],
            headers: ["TOKEN": session.token, "LOGIN_USER": session.loginUser])
    }

    // MARK: - 短信验证码登录（best-effort，字段名未经证实）

    static func sendVerifyCode(phone: String) async throws {
        let response = try await postJSON(
            urlString: "\(baseURL)/baiyunuser/account/getVerifyCode",
            body: ["phone": phone])
        let state = response["state"] as? Bool ?? false
        let code = stringValue(response["code"])
        guard state || code == "0000" else {
            let msg = stringValue(response["msg"])
            throw APIError.message(
                (msg.isEmpty ? "验证码发送失败" : msg) +
                "。短信接口字段未经证实，如持续失败请改用身份证方式获取。")
        }
    }

    static func fetchDoorsBySMS(phone: String, verifyCode: String) async throws -> [DoorConfig] {
        let session: Keychain.Session
        do {
            session = try await login(phone: phone, idcardNo: "", verifyCode: verifyCode)
        } catch {
            throw APIError.message(
                "短信登录失败：\(error.localizedDescription)。短信接口字段未经证实，请改用身份证方式获取。")
        }
        let doors = try await fetchEntranceGuardList(session: session)
        if doors.isEmpty { throw APIError.message("未获取到门禁信息") }
        return doors
    }

    // MARK: - 返回解析（对照 api.js collectEntranceGuardItems / config 页 normalizeFetchedConfig）

    private static func collectEntranceGuardItems(_ node: Any?) -> [[String: Any]] {
        var merged: [[String: Any]] = []
        func walk(_ value: Any?) {
            guard let value else { return }
            if let array = value as? [Any] {
                for item in array { walk(item) }
                return
            }
            guard let dict = value as? [String: Any] else { return }
            if let dataList = dict["data_list"] as? [[String: Any]] {
                merged.append(contentsOf: dataList)
            }
            if let obj = dict["obj"] {
                if let objArray = obj as? [[String: Any]],
                   objArray.contains(where: { $0["macNum"] != nil || $0["MAC_NUM"] != nil }) {
                    merged.append(contentsOf: objArray)
                } else {
                    walk(obj)
                }
            }
            if let data = dict["data"] {
                walk(data)
            }
        }
        walk(node)
        return merged
    }

    /// 字段兼容：address/name、macNum/MAC_NUM、productKey/PRODUCT_KEY、bluetoothName/BLUETOOTH_NAME
    static func normalizeFetchedItem(_ item: [String: Any]) -> DoorConfig? {
        func pick(_ keys: [String]) -> String {
            for key in keys {
                let value = stringValue(item[key]).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { return value }
            }
            return ""
        }
        let config = DoorConfig(
            doorName: pick(["address", "name", "doorName", "guardName"]),
            mac: pick(["macNum", "MAC_NUM", "mac"]),
            key: pick(["productKey", "PRODUCT_KEY", "key"]),
            bluetoothName: pick(["bluetoothName", "BLUETOOTH_NAME", "bleName"]))
        return config.isValid ? config : nil
    }

    // MARK: - 抓包凭据导入（best-effort）

    /// 从 HAR / 抓包文本中提取 openId、148+ 位 hex 加密串、cloud_shield_token。
    static func extractCaptureCredentials(from text: String) -> Keychain.CaptureCredentials? {
        func firstMatch(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(text.startIndex..., in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges > 1,
                  let matchRange = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[matchRange])
        }
        guard let openId = firstMatch(#"(o[A-Za-z0-9_-]{20,40})"#),
              let encrypted = firstMatch(#"([0-9A-Fa-f]{148,})"#) else {
            return nil
        }
        let token = firstMatch(#"cloud_shield_token["'\s:=]+([A-Za-z0-9._\-+/=]{8,})"#)
        return Keychain.CaptureCredentials(openId: openId,
                                          encryptedHex: encrypted,
                                          cloudShieldToken: token)
    }

    /// 用抓包凭据尝试调用小程序接口获取门禁列表。
    /// 接口参数未经证实，解析不到门禁时明确报错，不假装成功。
    static func fetchDoorsByCaptureCredentials(
        _ credentials: Keychain.CaptureCredentials) async throws -> [DoorConfig] {
        var headers: [String: String] = [
            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) " +
                "AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 " +
                "MicroMessenger/8.0.49(0x18003137) NetType/WIFI Language/zh_CN",
            "Referer": "https://servicewechat.com/"
        ]
        if let token = credentials.cloudShieldToken {
            headers["cloud_shield_token"] = token
        }

        // 1) 登录换会话
        let loginBody: [String: Any] = [
            "openId": credentials.openId,
            "encryptedData": credentials.encryptedHex,
            "data": credentials.encryptedHex
        ]
        let loginResponse = try await postJSON(
            urlString: "\(miniProgramBaseURL)/p_021_health_passport/api_007_wbyw_002/go_home_service_login",
            body: loginBody, headers: headers)
        if let doors = parseDoorsDeep(loginResponse), !doors.isEmpty {
            return doors
        }

        // 2) 拉门禁列表（把登录返回里可能的 token 一并带上）
        var listBody: [String: Any] = [
            "openId": credentials.openId,
            "encryptedData": credentials.encryptedHex
        ]
        for key in ["token", "sessionId", "session_id", "accessToken"] {
            let value = stringValue(loginResponse[key])
            if !value.isEmpty { listBody[key] = value }
            if let obj = loginResponse["obj"] as? [String: Any] {
                let nested = stringValue(obj[key])
                if !nested.isEmpty { listBody[key] = nested }
            }
        }
        let listResponse = try await postJSON(
            urlString: "\(miniProgramBaseURL)/p_021_health_passport/api_007_wbyw_002/get_guard_list_by_phone",
            body: listBody, headers: headers)
        if let doors = parseDoorsDeep(listResponse), !doors.isEmpty {
            return doors
        }

        let loginMsg = stringValue(loginResponse["msg"])
        let listMsg = stringValue(listResponse["msg"])
        throw APIError.message(
            "抓包凭据已保存，但接口未返回可解析的门禁列表" +
            (loginMsg.isEmpty ? "" : "（登录：\(loginMsg)）") +
            (listMsg.isEmpty ? "" : "（列表：\(listMsg)）") +
            "。该接口参数未经证实，请改用身份证方式获取，或重新抓包后重试。")
    }

    /// 深度扫描任意 JSON，找出含 MAC/Key 的门禁条目。
    private static func parseDoorsDeep(_ node: Any?) -> [DoorConfig]? {
        var doors: [DoorConfig] = []
        func walk(_ value: Any?) {
            guard let value else { return }
            if let array = value as? [Any] {
                for item in array { walk(item) }
                return
            }
            guard let dict = value as? [String: Any] else { return }
            if let config = normalizeFetchedItem(dict) {
                doors.append(config)
                return
            }
            for child in dict.values { walk(child) }
        }
        walk(node)
        return doors.isEmpty ? nil : doors
    }
}
