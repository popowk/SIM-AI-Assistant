#if os(macOS)
import SwiftUI
import SIMAICore

/// One shared settings surface for either supported robot provider.
struct WebhookSettingsView: View {
    @EnvironmentObject private var model: AssistantModel
    @State private var showWebhook = false

    private var callBusy: Bool {
        model.callInProgress
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let provider = WebhookProvider.detect(model.webhookDraft)
            HStack {
                if showWebhook {
                    TextField("Webhook 地址",
                              text: $model.webhookDraft)
                        .textFieldStyle(.roundedBorder)
                } else {
                    SecureField("飞书 / 企业微信 Webhook",
                                text: $model.webhookDraft)
                        .textFieldStyle(.roundedBorder)
                }
                Button {
                    showWebhook.toggle()
                } label: {
                    Image(systemName: showWebhook ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(showWebhook ? "隐藏 Webhook 地址" : "显示 Webhook 地址")
                .help(showWebhook ? "隐藏地址" : "显示地址")
            }

            if provider == nil && !model.webhookDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("请输入官方飞书或企业微信机器人地址")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if provider != .wecom {
                SecureField("飞书机器人签名密钥（可选）",
                            text: $model.webhookSigningSecretDraft)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("自动转发手机新短信（含验证码）", isOn: $model.webhookForwardEnabled)
            Toggle("运行异常通知", isOn: Binding(get: { model.healthAlertsEnabled }, set: {
                model.setHealthAlertsEnabled($0)
            })).disabled(!model.webhookSavedOnMac || callBusy || model.appUpdating)
                .help("自动接待启用时，连接、Shizuku、音频或本地引擎持续异常后通知；恢复时通知。不含号码或录音。")
            if model.healthAlertsEnabled && !model.healthAlertStatus.isEmpty {
                Text(model.healthAlertStatus).font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("保存并同步") { model.saveWebhookSettings() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.webhookSyncBusy || model.appUpdating || callBusy)
                if model.webhookSavedOnMac {
                    Menu("更多") {
                        Button("同步已保存配置") { model.syncWebhookSettings() }
                        Button("测试机器人") { model.testSavedWebhook() }
                    }.fixedSize().disabled(model.webhookSyncBusy || model.appUpdating || callBusy)
                }
            }

            if model.webhookSyncBusy || !model.webhookSyncStatus.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    if model.webhookSyncBusy { ProgressView().controlSize(.small) }
                    Text(model.webhookSyncStatus).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }
}
#endif
