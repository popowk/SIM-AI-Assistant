#if os(macOS)
import SwiftUI
import SIMAICore

/// One shared settings surface for either supported robot provider.
struct WebhookSettingsView: View {
    @EnvironmentObject private var model: AssistantModel
    @State private var showWebhook = false

    private var callBusy: Bool {
        model.liveVoiceActive || model.liveVoiceStarting ||
        model.livePhoneState == "RINGING" || model.livePhoneState == "OFFHOOK"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if showWebhook {
                    TextField("飞书或企业微信 Webhook 地址",
                              text: $model.webhookDraft)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("粘贴飞书或企业微信 Webhook 地址",
                                text: $model.webhookDraft)
                        .textFieldStyle(.roundedBorder)
                }
                Button(showWebhook ? "隐藏" : "显示") {
                    showWebhook.toggle()
                }
                .buttonStyle(.borderless)
            }

            if let provider = WebhookProvider.detect(model.webhookDraft) {
                Text("已识别：\(provider.label)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !model.webhookDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("请输入官方飞书或企业微信机器人地址")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if WebhookProvider.detect(model.webhookDraft) != .wecom {
                SecureField("飞书机器人签名密钥（可选）",
                            text: $model.webhookSigningSecretDraft)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("自动转发手机新短信（含验证码）", isOn: $model.webhookForwardEnabled)

            HStack {
                Button("保存并同步") { model.saveWebhookSettings() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.webhookSyncBusy || model.appUpdating || callBusy)
                if model.webhookSavedOnMac {
                    Menu("更多") {
                        Button("同步已保存配置") { model.syncWebhookSettings() }
                        Button("测试已保存机器人") { model.testSavedWebhook() }
                    }.disabled(model.webhookSyncBusy || model.appUpdating || callBusy)
                }
            }

            if model.webhookSyncBusy {
                ProgressView().controlSize(.small)
            }
            Text(model.webhookSyncStatus)
                .font(.caption.weight(.medium))

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
