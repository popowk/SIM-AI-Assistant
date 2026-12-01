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
                              text: $model.feishuWebhookDraft)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("粘贴飞书或企业微信 Webhook 地址",
                                text: $model.feishuWebhookDraft)
                        .textFieldStyle(.roundedBorder)
                }
                Button(showWebhook ? "隐藏" : "显示") {
                    showWebhook.toggle()
                }
                .buttonStyle(.borderless)
            }

            if let provider = WebhookProvider.detect(model.feishuWebhookDraft) {
                Text("已识别：\(provider.label)")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !model.feishuWebhookDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("请输入官方飞书或企业微信机器人地址")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if WebhookProvider.detect(model.feishuWebhookDraft) != .wecom {
                SecureField("飞书机器人签名密钥（可选）",
                            text: $model.feishuSigningSecretDraft)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("自动转发手机新短信（含验证码）", isOn: $model.feishuForwardEnabled)

            HStack {
                Button("保存并同步") { model.saveFeishuSettings() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.feishuSyncBusy || model.appUpdating || callBusy)
                if model.feishuSavedOnMac {
                    Menu("更多") {
                        Button("同步已保存配置") { model.syncFeishuSettings() }
                        Button("测试已保存机器人") { model.testSavedWebhook() }
                    }.disabled(model.feishuSyncBusy || model.appUpdating || callBusy)
                }
            }

            if model.feishuSyncBusy {
                ProgressView().controlSize(.small)
            }
            Text(model.feishuSyncStatus)
                .font(.caption.weight(.medium))

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
