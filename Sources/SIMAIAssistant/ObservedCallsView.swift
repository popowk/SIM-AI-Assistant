#if os(macOS)
import SwiftUI
import SIMAICore

struct ObservedCallsView: View {
    @EnvironmentObject private var model: AssistantModel
    @State private var search = ""
    @State private var filter = "all"
    @State private var simFilter = -1
    @State private var selected: String?
    @State private var note = ""
    @State private var confirmEnable = false
    @State private var deleteID: String?
    @State private var confirmDelete = false

    private var filtered: [ObservedCall] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.observedCalls.reversed().filter { r in
            (filter == "all" || r.outcome.rawValue == filter) &&
            (simFilter == -1 || r.simSlot == simFilter) &&
            (query.isEmpty || (r.number ?? "").localizedCaseInsensitiveContains(query) ||
             r.note.localizedCaseInsensitiveContains(query) || r.began.formatted().localizedCaseInsensitiveContains(query))
        }
    }
    private var current: ObservedCall? { filtered.first { $0.id == selected } }
    private func title(_ outcome: ObservedCall.Outcome) -> String {
        switch outcome {
        case .answered: return "已接"
        case .unanswered: return "未接/拒接"
        case .uncertain: return "未确认"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("记录来电", isOn: Binding(get: { model.callHistoryEnabled }, set: {
                if $0 { confirmEnable = true } else { model.setCallHistoryEnabled(false) }
            })).disabled(model.callInProgress)
            TextField("搜索号码、时间、备注", text: $search)
            Picker("筛选", selection: $filter) {
                Text("全部").tag("all")
                Text("已接").tag("answered")
                Text("未接").tag("unanswered")
                Text("未确认").tag("uncertain")
            }.pickerStyle(.segmented).labelsHidden()
            Picker("SIM", selection: $simFilter) {
                Text("全部卡").tag(-1)
                Text("SIM 1").tag(0)
                Text("SIM 2").tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            List(selection: $selected) {
                ForEach(filtered) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(r.number ?? "未知号码").font(.body.weight(.medium))
                            Spacer()
                            Text(title(r.outcome)).font(.caption)
                        }
                        Text(r.began.formatted(date: .abbreviated, time: .shortened) +
                             (r.seconds.map { " · \($0) 秒" } ?? "") + (r.simSlot.map { " · SIM \($0 + 1)" } ?? "")).font(.caption).foregroundStyle(.secondary)
                        if !r.note.isEmpty { Text(r.note).font(.caption).lineLimit(1) }
                    }.tag(r.id)
                }
            }.frame(minHeight: 140)
            if filtered.isEmpty {
                Text(model.observedCalls.isEmpty ? "暂无来电记录" : "没有匹配记录")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let r = current { detail(r) }
            if !model.callHistoryError.isEmpty {
                Text(model.callHistoryError).font(.caption).foregroundStyle(.red)
            }
        }
        .onAppear { model.loadObservedCalls(); resetSelection() }
        .onChange(of: selected) { _ in note = current?.note ?? "" }
        .onChange(of: search) { _ in resetSelection() }
        .onChange(of: filter) { _ in resetSelection() }
        .onChange(of: simFilter) { _ in resetSelection() }
        .confirmationDialog("启用本地来电记录？", isPresented: $confirmEnable, titleVisibility: .visible) {
            Button("启用") { model.setCallHistoryEnabled(true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("保存 Mac 运行时观察到的号码、时间、通话状态和备注，不录音、不转发、不导入手机历史。最多 10,000 条；关闭后保留已有记录。")
        }
        .confirmationDialog("删除选中来电记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let id = deleteID { model.deleteObservedCall(id) }
                deleteID = nil
                resetSelection()
            }
            Button("取消", role: .cancel) { deleteID = nil }
        } message: { Text("仅删除来电记录和备注；录音文件在「录音」中单独管理。") }
    }
    private func detail(_ r: ObservedCall) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(r.number ?? "未知号码").textSelection(.enabled)
            HStack {
                TextField("备注（最多 300 字）", text: $note)
                Button("保存") { model.saveObservedCallNote(r.id, note: note) }
                    .disabled(note == r.note || note.count > 300)
                Button(role: .destructive) {
                    deleteID = r.id; confirmDelete = true
                } label: { Image(systemName: "trash") }
                    .accessibilityLabel("删除来电记录")
            }.disabled(model.callInProgress || model.appUpdating)
        }
    }
    private func resetSelection() {
        // Filtering a still-visible row must not discard an unsaved note.
        if current == nil {
            selected = filtered.first?.id
            note = current?.note ?? ""
        }
    }
}
#endif
