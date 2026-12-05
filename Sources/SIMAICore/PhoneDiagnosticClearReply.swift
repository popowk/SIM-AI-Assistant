import Foundation

public enum PhoneDiagnosticClearReply {
    public static func result(status: Int, data: Data) -> String {
        switch status {
        case 200:
            struct Reply: Decodable { let cleared: Bool }
            guard data.count <= 1024,
                  let reply = try? JSONDecoder().decode(Reply.self, from: data),
                  reply.cleared else { return "WIFI_CLEAR_NOT_CONFIRMED" }
            return "CLEARED"
        case 404, 405: return "WIFI_OLD_APK"
        case 403: return "WIFI_AUTH_REJECTED"
        case 409: return "PHONE_BUSY_OR_UNCONFIRMED"
        default: return "WIFI_CLEAR_NOT_CONFIRMED"
        }
    }

    public static func message(_ result: String) -> String {
        switch result {
        case "CLEARED": return "手机应用日志已清空"
        case "WIFI_OLD_APK": return "手机版本不支持无线清理，请更新 APK"
        case "WIFI_NOT_CONNECTED": return "手机未连接，未清理手机日志"
        case "WIFI_AUTH_REJECTED": return "手机拒绝当前信任，未清理手机日志"
        case "PHONE_BUSY_OR_UNCONFIRMED": return "手机忙碌或未确认空闲，未清理手机日志"
        case "WIFI_CLEAR_NOT_CONFIRMED": return "手机日志清理结果未确认，请检查连接"
        default: return "手机日志未确认清空：" + result
        }
    }
}
