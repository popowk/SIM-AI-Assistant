#if os(macOS)
import Foundation
import SIMAICore

@MainActor
extension AssistantModel {
    var canSendSMS: Bool {
        !smsSendBusy && canPerformPhoneMaintenance && livePhoneState == "IDLE" &&
        (useShizukuWiFi ? wifiDirectActive && shizukuTransport != nil : bridgeLink != nil)
    }

    func sendSMS(_ sms: OutgoingSMS) async -> Bool {
        guard canSendSMS, let body = try? JSONEncoder().encode(sms) else {
            smsSendStatus = "手机未连接或正在通话，请空闲后发送"
            return false
        }
        if let session = sms.phoneSession, session != bridgeCursor.session {
            smsSendStatus = "手机连接已变化，请重新选择并确认"
            return false
        }
        if let id = sms.subscriptionId {
            guard sms.phoneSession == bridgeCursor.session,
                  phoneSIMCards.contains(where: { $0.subscriptionId == id && $0.slot == sms.simSlot }) else {
                smsSendStatus = "SIM 卡已变化，请重新选择"
                return false
            }
        }
        smsSendBusy = true
        smsSendStatus = "正在提交短信…"
        defer { smsSendBusy = false }
        do {
            let status: Int
            let data: Data
            if useShizukuWiFi, let transport = shizukuTransport {
                (status, data) = try await transport.request("/sms/send", method: "POST", jsonBody: body)
            } else if !useShizukuWiFi, let link = bridgeLink,
                      let url = URL(string: "http://127.0.0.1:\(link.localPort)/sms/send") {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 8
                request.setValue(link.token, forHTTPHeaderField: "X-SIMAI-Token")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
                request.httpBody = body
                let (reply, response) = try await directBridgeSession.data(for: request)
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
                data = reply
            } else {
                smsSendStatus = "连接不可用，未发送"
                return false
            }
            let code = CompanionAPKUpdateReply.code(from: data)
            if status == 200 && code == "SUBMITTED" {
                smsSendStatus = "已提交至手机短信系统（送达未确认）"
                return true
            }
            switch code {
            case "SEND_PERMISSION_REQUIRED": smsSendStatus = "请在手机 Companion 点击「授权发送短信」"
            case "NO_DEFAULT_SIM": smsSendStatus = "请选择 SIM 卡或在手机设置默认短信 SIM 卡"
            case "SIM_SELECTION_CHANGED": smsSendStatus = "SIM 卡或手机连接已变化，未发送；请重新选择"
            case "PHONE_BUSY": smsSendStatus = "手机正在通话、更新或处理短信，未发送"
            case "INVALID_SMS": smsSendStatus = "号码或短信内容不符合要求"
            case "DUPLICATE_REQUEST": smsSendStatus = "该请求已处理，未重复发送"
            case "SMS_UNAVAILABLE": smsSendStatus = "手机无法提交短信，未发送"
            case "not_found", "usb_configuration_only": smsSendStatus = "请更新手机 Companion APK"
            case "forbidden": smsSendStatus = "手机连接授权失效，未发送"
            default: smsSendStatus = "短信结果未确认，请核对后再发送；未自动重试"
            }
        } catch {
            smsSendStatus = "连接中断，短信结果未确认；未自动重试"
        }
        return false
    }
}
#endif
