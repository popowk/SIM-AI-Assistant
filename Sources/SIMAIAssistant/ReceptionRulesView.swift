#if os(macOS)
import SwiftUI
import SIMAICore

struct ReceptionRulesView: View {
    @EnvironmentObject private var model: AssistantModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReceptionRules
    @State private var blacklist: String
    @State private var whitelist: String
    @State private var invalid = false
    private let simSlot: Int?

    init(rules: ReceptionRules, simSlot: Int? = nil) {
        self.simSlot = simSlot
        _draft = State(initialValue: rules)
        _blacklist = State(initialValue: rules.blacklist.joined(separator: "\n"))
        _whitelist = State(initialValue: rules.whitelist.joined(separator: "\n"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(simSlot.map { "SIM \($0 + 1) 接待规则" } ?? "全局接待规则").font(.headline)
            Text("黑名单").font(.subheadline.weight(.medium))
            TextEditor(text: $blacklist).font(.body.monospaced()).frame(height: 70)
                .border(Color.secondary.opacity(0.3))
                .accessibilityLabel("黑名单，每行一个号码")
            Text("白名单").font(.subheadline.weight(.medium))
            TextEditor(text: $whitelist).font(.body.monospaced()).frame(height: 70)
                .border(Color.secondary.opacity(0.3))
                .accessibilityLabel("白名单，每行一个号码")
            Toggle("仅接待白名单", isOn: $draft.whitelistOnly)
            Text("每行一个号码，精确匹配（含国家区号）。黑名单优先；名单限制启用时未知号码不自动接听，人工接听不受限制。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("定时接待", isOn: $draft.scheduleEnabled)
            if draft.scheduleEnabled { schedule }
            if invalid {
                Text("号码或时间设置无效（每个名单最多 500 个号码）。").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(model.callInProgress || model.appUpdating)
            }
        }.padding(12).frame(width: 370)
    }
    private var schedule: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ForEach([2,3,4,5,6,7,1], id: \.self) { day in
                    Toggle(["日","一","二","三","四","五","六"][day - 1],
                        isOn: Binding(get: { draft.weekdays.contains(day) }, set: {
                            if $0 { draft.weekdays.insert(day) } else { draft.weekdays.remove(day) }
                        })).toggleStyle(.button)
                }
            }
            HStack {
                DatePicker("开始", selection: timeBinding(\ReceptionRules.startMinute), displayedComponents: .hourAndMinute)
                DatePicker("结束", selection: timeBinding(\ReceptionRules.endMinute), displayedComponents: .hourAndMinute)
            }
            Text("按 Mac 本地时间；结束早于开始时跨夜，相同则全天。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
    private func timeBinding(_ key: WritableKeyPath<ReceptionRules, Int>) -> Binding<Date> {
        Binding(get: {
            let minute = draft[keyPath: key]
            return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            draft[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }
    private func save() {
        guard let black = ReceptionRules.parse(blacklist), let white = ReceptionRules.parse(whitelist) else { invalid = true; return }
        draft.blacklist = black
        draft.whitelist = white
        guard draft.isValid else { invalid = true; return }
        let saved = simSlot.map { model.saveSIMReception($0, rules: draft) } ?? model.saveReceptionRules(draft)
        guard saved else { invalid = true; return }
        dismiss()
    }
}
#endif
