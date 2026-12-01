import Foundation

public enum WebhookProvider: Equatable {
    case feishu, wecom

    public static func detect(_ input: String) -> Self? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 512,
              let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(),
              parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        if host == "open.feishu.cn" || host == "open.larksuite.com" {
            guard parts.percentEncodedQuery == nil,
                  parts.percentEncodedPath.range(of: "^/open-apis/bot/v2/hook/[A-Za-z0-9-]{8,100}$",
                    options: .regularExpression) != nil else { return nil }
            return .feishu
        }
        if host == "qyapi.weixin.qq.com", parts.percentEncodedPath == "/cgi-bin/webhook/send",
           let query = parts.percentEncodedQuery,
           query.range(of: "^key=[A-Za-z0-9-]{8,100}$", options: .regularExpression) != nil {
            return .wecom
        }
        return nil
    }

    public var label: String { self == .wecom ? "企业微信" : "飞书" }
    public var textByteLimit: Int { self == .wecom ? 2048 : 12000 }
    public func boundedText(_ text: String) -> String {
        let limit = textByteLimit
        guard text.utf8.count > limit else { return text }
        let suffix = "\n（文字过长，已截断）"
        let budget = limit - suffix.utf8.count
        var result = "", count = 0
        for character in text {
            let size = String(character).utf8.count
            if count + size > budget { break }
            result.append(character)
            count += size
        }
        return result + suffix
    }
}

public enum WebhookAcknowledgment: Equatable {
    case confirmed, rejected, uncertain

    private struct FeishuResponse: Decodable {
        let code: Int?
        let StatusCode: Int?
    }
    private struct WeComResponse: Decodable {
        let errcode: Int
    }

    public static func parse(_ data: Data, provider: WebhookProvider) -> Self {
        guard data.count <= 65536 else { return .uncertain }
        let decoder = JSONDecoder()
        switch provider {
        case .feishu:
            guard let response = try? decoder.decode(FeishuResponse.self, from: data),
                  let code = response.code ?? response.StatusCode else { return .uncertain }
            if let modern = response.code, let legacy = response.StatusCode, modern != legacy {
                return .uncertain
            }
            return code == 0 ? .confirmed : .rejected
        case .wecom:
            guard let response = try? decoder.decode(WeComResponse.self, from: data) else { return .uncertain }
            return response.errcode == 0 ? .confirmed : .rejected
        }
    }
}
