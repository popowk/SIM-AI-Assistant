#if os(macOS)
import SwiftUI
import SIMAICore

struct DirectWiFiPairingView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var discovery: BonjourWiFiScanner

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("无线配对").font(.headline)
            Text("手机点击「配对 Mac」，核对两端配对码并确认。").font(.caption)
            if discovery.candidates.isEmpty {
                Text("正在发现同一局域网内的 Companion…").foregroundStyle(.secondary).font(.caption)
            }
            ForEach(discovery.candidates, id: \.self) { candidate in
                Button(candidate.host) { model.startDirectWiFiPairing(candidate); dismiss() }
                    .disabled(!model.canPerformPhoneMaintenance)
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
            }
        }
        .padding(10).frame(width: 320)
    }
}
#endif
