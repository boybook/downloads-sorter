import SwiftUI
import AppKit
import SorterCore

// MARK: - 日志页：中间栏是记录列表，右侧详情栏显示选中记录

struct LogsPage: View {
    @Environment(AppModel.self) private var model
    @State private var filter: LogEntry.Kind?
    @State private var search = ""
    @State private var confirmClear = false

    private var filtered: [LogEntry] {
        model.logs.filter { e in
            (filter == nil || e.kind == filter)
                && (search.isEmpty || [e.fileName, e.ruleName, e.sourcePath, e.destinationPath, e.message]
                    .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        @Bindable var model = model
        let undone = model.undoneIDs
        let rows = filtered

        Table(rows, selection: $model.selectedLogIDs) {
            TableColumn("时间") { e in
                Text(e.date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(110)
            TableColumn("操作") { e in KindLabel(entry: e, undone: undone.contains(e.id)) }
                .width(96)
            TableColumn("文件") { e in Text(e.fileName ?? e.message ?? "—").help(e.fileName ?? e.message ?? "") }
            TableColumn("规则") { e in Text(e.ruleName ?? "—").foregroundStyle(.secondary) }
                .width(60)
        }
        .contextMenu(forSelectionType: LogEntry.ID.self) { ids in
            LogActions(entries: model.logs.filter { ids.contains($0.id) })
        } primaryAction: { ids in
            if let id = ids.first, let e = model.logs.first(where: { $0.id == id }), !e.currentPath.isEmpty {
                model.revealInFinder(e.currentPath)
            }
        }
        .overlay {
            if model.logs.isEmpty {
                ContentUnavailableView("还没有操作记录", systemImage: "list.bullet.clipboard",
                                       description: Text("每次移动、创建目录和撤销都会记录在这里。"))
            } else if rows.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "搜索文件、规则、路径")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("类型", selection: $filter) {
                        Text("全部类型").tag(LogEntry.Kind?.none)
                        Divider()
                        ForEach(LogEntry.Kind.allCases, id: \.self) { Text($0.title).tag(LogEntry.Kind?.some($0)) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(filter?.title ?? "全部类型", systemImage: "line.3.horizontal.decrease.circle")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu("更多", systemImage: "ellipsis") {
                    Button("打开日志文件夹") { model.openFolder(model.logStore.fileURL.deletingLastPathComponent().path) }
                    Divider()
                    Button("清空日志…", role: .destructive) { confirmClear = true }
                        .disabled(model.logs.isEmpty)
                }
            }
            // 和规则页一致：按钮与右侧栏分隔线之间留出间距
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        .onAppear {
            model.refreshFileState()
            // 调试：DOWNLOADS_SORTER_OPEN=log 时选中最近一条移动记录，用于检查详情栏
            if ProcessInfo.processInfo.environment["DOWNLOADS_SORTER_OPEN"] == "log",
               let e = model.logs.first(where: { $0.kind == .moved }) {
                model.selectedLogIDs = [e.id]
            }
        }
        .confirmationDialog("清空所有操作日志？", isPresented: $confirmClear) {
            Button("清空", role: .destructive) { model.clearLogs(); model.selectedLogIDs = [] }
        } message: {
            Text("清空后无法再通过日志撤销之前的移动。已归档的旧日志文件不受影响。")
        }
    }
}

/// 右侧详情栏：选中记录的完整信息与操作
struct LogDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let entries = model.logs.filter { model.selectedLogIDs.contains($0.id) }
        if entries.count == 1, let e = entries.first {
            Form {
                Section {
                    LabeledContent("操作") { KindLabel(entry: e, undone: model.undoneIDs.contains(e.id)) }
                    LabeledContent("时间", value: e.date.formatted(date: .abbreviated, time: .standard))
                    LabeledContent("触发", value: e.trigger.title)
                    if let r = e.ruleName { LabeledContent("规则", value: r) }
                }
                Section {
                    if let f = e.fileName { LabeledContent("文件", value: f) }
                    if let p = e.sourcePath { LabeledContent("原位置") { PathText(path: p) } }
                    if let p = e.destinationPath { LabeledContent(e.kind == .createdDirectory ? "目录" : "新位置") { PathText(path: p) } }
                    if let m = e.message { LabeledContent("说明") { Text(m).textSelection(.enabled) } }
                } footer: {
                    LogActionBar(entry: e)
                }
            }
            .formStyle(.grouped)
        } else if entries.count > 1 {
            ContentUnavailableView {
                Label("已选择 \(entries.count) 条记录", systemImage: "checklist")
            } actions: {
                LogActions(entries: entries)
            }
        } else {
            ContentUnavailableView("选择一条记录", systemImage: "doc.text.magnifyingglass",
                                   description: Text("双击记录可在 Finder 中显示文件，右键或在这里撤销移动。"))
        }
    }
}

struct PathText: View {
    let path: String
    var body: some View {
        Text(PathUtil.abbreviate(URL(fileURLWithPath: path)))
            .textSelection(.enabled)
            .multilineTextAlignment(.trailing)
    }
}

/// 记录的操作按钮：撤销、在 Finder 中显示、复制路径（右键菜单与详情栏共用）
/// 详情栏底部的一排操作按钮：放在卡片外、靠右，主要操作在最右
struct LogActionBar: View {
    @Environment(AppModel.self) private var model
    let entry: LogEntry

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.currentPath, forType: .string)
            }
            Button("在 Finder 中显示") { model.revealInFinder(entry.currentPath) }
            if model.canUndo(entry) {
                Button("撤销移动") { model.undo([entry.id]) }
                    .help("把文件放回原位置；原位置已有同名文件时不会覆盖")
            }
        }
        .disabled(entry.currentPath.isEmpty)
        .padding(.top, 4)
    }
}

struct LogActions: View {
    @Environment(AppModel.self) private var model
    let entries: [LogEntry]

    var body: some View {
        let undoable = entries.filter(model.canUndo)
        Button(undoable.count > 1 ? "撤销 \(undoable.count) 次移动" : "撤销移动（放回原处）",
               systemImage: "arrow.uturn.backward") {
            model.undo(Set(undoable.map(\.id)))
        }
        .disabled(undoable.isEmpty)
        if let e = entries.first, entries.count == 1 {
            Button("在 Finder 中显示", systemImage: "folder") { model.revealInFinder(e.currentPath) }
                .disabled(e.currentPath.isEmpty)
            Button("复制路径", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(e.currentPath, forType: .string)
            }
            .disabled(e.currentPath.isEmpty)
        }
    }
}

extension LogEntry {
    /// 文件或目录现在所在的位置
    var currentPath: String {
        switch kind {
        case .moved, .undone, .createdDirectory: destinationPath ?? ""
        case .failed: sourcePath ?? destinationPath ?? ""
        case .runSummary: sourcePath ?? ""
        }
    }
}

struct KindLabel: View {
    let entry: LogEntry
    let undone: Bool

    var body: some View {
        let (icon, color): (String, Color) = switch entry.kind {
        case .moved: ("arrow.right.circle.fill", .blue)
        case .failed: ("xmark.circle.fill", .red)
        case .createdDirectory: ("folder.fill.badge.plus", .green)
        case .undone: ("arrow.uturn.backward.circle.fill", .orange)
        case .runSummary: ("checklist", .secondary)
        }
        Label {
            Text(undone ? "\(entry.kind.title) · 已撤销" : entry.kind.title)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }
}
