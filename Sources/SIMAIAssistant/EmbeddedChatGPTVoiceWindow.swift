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
    @State private var showSettings = false
    @State private var showAudioDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("启动 Voice") { model.tryStartEmbeddedVoice() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!browser.loaded)
                Spacer()
                Button {
                    browser.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重新加载 ChatGPT")
                .help("重新加载")
                Menu {
                    Button("浏览器打开") { NSWorkspace.shared.open(browser.configuredURL) }
                    Button(showSettings ? "收起设置" : "设置") { showSettings.toggle() }
                } label: { Image(systemName: "gearshape") }
                    .fixedSize().accessibilityLabel("Voice 设置")
            }
            if showSettings {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField("ChatGPT 地址", text: $browser.destinationDraft)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("固定 ChatGPT 页面地址")
                        Button("保存") { browser.saveDestination() }
                    }
                    .help("仅支持官方 chatgpt.com，包括自定义 GPT 或已有对话。")
                    Toggle("始终允许 ChatGPT 麦克风", isOn: Binding(
                        get: { browser.alwaysAllowOfficialMicrophone },
                        set: { browser.setAlwaysAllowOfficialMicrophone($0) }
                    ))
                    .help("只允许官方 chatgpt.com 的麦克风，不授权摄像头；关闭后逐次询问。macOS 权限仍需单独确认。")
                    Toggle("自动启动 Voice（实验）", isOn: Binding(
                        get: { browser.automaticVoiceButtonEnabled },
                        set: { model.setEmbeddedVoiceAutoStart($0) }
                    ))
                }
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
            if browser.isolatedAudioOutputEnabled {
                HStack {
                    Label(browser.isolatedMicrophoneReady ? "输入已验证" : "输入待验证",
                          systemImage: browser.isolatedMicrophoneReady ? "mic.fill" : "mic.slash")
                    Label(browser.isolatedOutputReady ? "输出已验证" : "输出待验证",
                          systemImage: browser.isolatedOutputReady ? "checkmark.shield" : "speaker.slash")
                    Spacer()
                    Button("检查") {
                        browser.checkMicrophoneCapture()
                        browser.routeCurrentVoiceAudioIfNeeded(force: true)
                    }
                }.font(.caption)
                DisclosureGroup("音频详情", isExpanded: $showAudioDetails) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(browser.isolatedMicrophoneStatus)
                        Text(browser.isolatedOutputStatus)
                        if model.livePhoneState == "OFFHOOK" && model.liveVoiceActive {
                            Text(browser.microphoneSignalStatus)
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            if browser.playbackBlocked {
                Label("请在网页内点击继续播放", systemImage: "hand.tap")
                    .font(.caption.weight(.medium))
            }
            Text(browser.status)
                .font(.caption)
                .foregroundStyle(.secondary)
            EmbeddedChatGPTWebView(controller: browser)
                .onAppear { browser.loadIfNeeded() }
                // The model owns browser teardown, not view disappearance.
                .frame(minHeight: 500)
        }
        .padding(8)
        .onAppear { browser.loadIfNeeded() }
    }
}
#endif
