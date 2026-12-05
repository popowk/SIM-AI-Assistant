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
            Text("手机 Companion 点击「配对 Mac」，选择对应设备。两端核对码一致后，在手机确认。").font(.caption)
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
        .padding(12).frame(width: 340)
    }
}
#endif
