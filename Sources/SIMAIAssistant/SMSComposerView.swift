#if os(macOS)
import SwiftUI
import SIMAICore

struct SMSComposerView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var message = ""
    @State private var pending: OutgoingSMS?
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("发送短信").font(.headline)
            TextField("收件号码（可带国际区号）", text: $number)
                .textFieldStyle(.roundedBorder)
                .disabled(model.smsSendBusy)
            TextEditor(text: $message)
                .font(.body)
                .frame(height: 100)
                .border(.secondary.opacity(0.25))
                .disabled(model.smsSendBusy)
                .accessibilityLabel("短信内容")
            HStack {
                Text("\(message.utf16.count)/500").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.smsSendBusy { ProgressView().controlSize(.small) }
                Button("关闭") { dismiss() }.disabled(model.smsSendBusy)
                Button("发送") {
                    pending = OutgoingSMS(number: number, message: message)
                    confirm = pending != nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canSendSMS || OutgoingSMS(number: number, message: message) == nil)
            }
            if !model.smsSendStatus.isEmpty {
                Text(model.smsSendStatus).font(.caption).foregroundStyle(.secondary)
            } else if !model.canSendSMS {
                Text("需连接手机且处于空闲状态").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 380)
        .interactiveDismissDisabled(model.smsSendBusy)
        .alert("确认发送短信？", isPresented: $confirm) {
            Button("取消", role: .cancel) { pending = nil }
            Button("确认发送") {
                guard let sms = pending else { return }
                pending = nil
                Task {
                    if await model.sendSMS(sms) { message = "" }
                }
            }
        } message: {
            Text("收件号码：\(pending?.number ?? "")\n\n\(pending?.message ?? "")\n\n使用手机默认短信 SIM 卡，可能产生运营商费用。")
        }
    }
}
#endif
