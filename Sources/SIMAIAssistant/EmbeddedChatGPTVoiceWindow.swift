#if os(macOS)
import AppKit
import SwiftUI
import WebKit

struct EmbeddedChatGPTWebView: NSViewRepresentable {
    @ObservedObject var controller: EmbeddedChatGPTVoiceBrowser
    func makeNSView(context: Context) -> WKWebView { controller.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct EmbeddedChatGPTVoiceWindow: View {
    @EnvironmentObject private var model: AssistantModel
    @ObservedObject var browser: EmbeddedChatGPTVoiceBrowser
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ChatGPT Voice · 内嵌浏览器")
                    .font(.headline)
                Spacer()
                Button("重新加载") { browser.reload() }
                Button("实验性启动 Voice") { model.tryStartEmbeddedVoice() }
                    .disabled(!browser.loaded)
                Button("外部浏览器打开") {
                    NSWorkspace.shared.open(browser.configuredURL)
                }
            }
            HStack {
                TextField("固定 ChatGPT 网址（例如自定义 GPT 或已有对话）",
                          text: $browser.destinationDraft)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("固定 ChatGPT 页面地址")
                Button("保存网址") { browser.saveDestination() }
                    .buttonStyle(.borderedProminent)
            }
            Toggle("网站权限：始终允许 ChatGPT 使用麦克风", isOn: Binding(
                get: { browser.alwaysAllowOfficialMicrophone },
                set: { browser.setAlwaysAllowOfficialMicrophone($0) }
            ))
            .font(.headline)
            Text("仅授权官方 chatgpt.com 的麦克风，不授权摄像头；关闭后每次询问。macOS 系统的首次麦克风授权依然需要确认。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("登录后自动尝试启动 Voice（实验）", isOn: Binding(
                get: { browser.automaticVoiceButtonEnabled },
                set: { model.setEmbeddedVoiceAutoStart($0) }
            ))
            if browser.isolatedAudioOutputEnabled {
                Label(browser.isolatedMicrophoneReady
                        ? "GPT 已确认使用 BlackHole 2ch 麦克风"
                        : "GPT 输入麦克风尚未通过验证",
                      systemImage: browser.isolatedMicrophoneReady ? "mic.fill" : "mic.slash")
                    .font(.caption.weight(.medium))
                Text(browser.isolatedMicrophoneStatus)
                    .font(.caption).foregroundStyle(.secondary)
                Text(model.livePhoneState == "OFFHOOK" && model.liveVoiceActive
                     ? browser.microphoneSignalStatus
                     : "电话尚未接通或 PCM 未建立；BlackHole 输入静音是预期状态，不能据此判断 GPT 故障")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label(browser.isolatedOutputReady ? "独立音频路由已就绪" : "独立音频路由待验证",
                          systemImage: browser.isolatedOutputReady
                              ? "checkmark.shield" : "speaker.slash")
                        .font(.caption.weight(.medium))
                    Button("检查 GPT 独立声音输出") {
                        browser.checkMicrophoneCapture()
                        browser.routeCurrentVoiceAudioIfNeeded(force: true)
                    }
                }
                Text(browser.isolatedOutputStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if browser.playbackBlocked {
                Label("ChatGPT 网页要求真人点击播放：请直接点击网页里的“继续播放”。Mac 的网站麦克风许可不能替代网页播放手势。", systemImage: "hand.tap")
                    .font(.caption.weight(.medium))
            }
            Text(browser.status)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("固定网址只允许官方 chatgpt.com（可选自定义 GPT／会话），不读取提示词。上方网站麦克风开关就是浏览器层面的允许/询问设置；macOS 系统隐私权限单独管理。")
                .font(.caption)
                .foregroundStyle(.secondary)
            EmbeddedChatGPTWebView(controller: browser)
                .onAppear { browser.loadIfNeeded() }
                // Browser teardown belongs to the owner model only AFTER
                // its window has been hidden. SwiftUI disappearance alone
                // must not blank a page during unrelated view transitions.
                .frame(minHeight: 500)
        }
        .padding(12)
        .onAppear { browser.loadIfNeeded() }
    }
}
#endif
