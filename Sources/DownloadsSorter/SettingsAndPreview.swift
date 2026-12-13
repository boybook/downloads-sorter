import SwiftUI
import SorterCore

// MARK: - 设置

enum SettingsSection: String, CaseIterable, Identifiable {
    case source, automation, ignored, system
    var id: String { rawValue }
    var title: String {
        switch self {
        case .source: "源目录"
        case .automation: "自动整理"
        case .ignored: "忽略的后缀"
        case .system: "系统"
        }
    }
    var icon: String {
        switch self {
        case .source: "tray.and.arrow.down"
        case .automation: "timer"
        case .ignored: "eye.slash"
        case .system: "gearshape.2"
        }
    }
}

/// 各设置分组的内容
struct SettingsSectionView: View {
    @Environment(AppModel.self) private var model
    @State private var showNextRunEditor = false
    let section: SettingsSection

    var body: some View {
        @Bindable var model = model
        switch section {
        case .source:
            Section {
                PathField(title: "路径", path: $model.config.settings.sourcePath)
            } header: {
                Text(section.title)
            } footer: {
                Text("只整理这个目录第一层的文件；子文件夹、隐藏文件和应用程序包不会被移动。")
                    .foregroundStyle(.secondary)
            }
        case .automation:
            Section {
                Toggle("定时整理", isOn: $model.autoRunEnabled)
                Picker("定时间隔", selection: $model.config.settings.intervalMinutes) {
                    ForEach([5, 15, 30, 60, 180, 360, 720, 1440], id: \.self) { m in
                        Text(AppModel.intervalText(m)).tag(m)
                    }
                }
                if model.autoRunEnabled, let next = model.nextRunDate {
                    LabeledContent("下次整理") {
                        HStack(spacing: 8) {
                            Text(model.formattedTime(next, includeToday: true))
                                .monospacedDigit()
                            Button("调整…") { showNextRunEditor = true }
                                .popover(isPresented: $showNextRunEditor, arrowEdge: .bottom) {
                                    NextRunEditorView(
                                        initialDate: next,
                                        onCancel: { showNextRunEditor = false }
                                    ) { chosen in
                                        model.setNextRunDate(chosen)
                                        showNextRunEditor = false
                                    }
                                    .environment(model)
                                }
                        }
                    }
                }
                Stepper("跳过 \(model.config.settings.minAgeMinutes) 分钟内修改过的文件",
                        value: $model.config.settings.minAgeMinutes, in: 0...1440)
                Toggle("整理时自动创建缺失的目标目录", isOn: $model.config.settings.autoCreateMissingDirectories)
                Toggle("新建目录时设置 Finder 文件夹图标", isOn: $model.config.settings.applyFolderIcons)
            } header: {
                Text(section.title)
            } footer: {
                Text("调整下次整理时间后，后续会按当前间隔从该时间起重复执行。不自动创建目录时，目标目录不存在的文件会被跳过，可在规则页工具栏点“创建目录”。开启文件夹图标后，新建的目标文件夹会带上规则的图标和颜色；已存在的文件夹可在规则编辑器里手动应用。")
                    .foregroundStyle(.secondary)
            }
        case .ignored:
            Section {
                TextField("后缀", value: $model.config.settings.ignoredExtensions, format: .extensionList,
                          prompt: Text("crdownload, part, download"))
            } header: {
                Text(section.title)
            } footer: {
                Text("浏览器下载中的临时文件不会被移动。多个后缀用逗号分隔。")
                    .foregroundStyle(.secondary)
            }
        case .system:
            Section(section.title) {
                Toggle("登录时自动启动", isOn: $model.launchAtLogin)
                LabeledContent("配置与日志") {
                    Text(PathUtil.abbreviate(model.dataDirectory)).textSelection(.enabled)
                    Button("打开") { model.openFolder(model.dataDirectory.path) }
                }
            }
        }
    }
}

/// 设置页（主窗口和 ⌘, 设置窗口共用）：全部分组平铺
struct SettingsPage: View {
    var body: some View {
        Form {
            ForEach(SettingsSection.allCases) { SettingsSectionView(section: $0) }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 调整下次整理时间

struct NextRunEditorView: View {
    @Environment(AppModel.self) private var model
    @State private var draftDate: Date
    let onCancel: () -> Void
    let onSave: (Date) -> Void

    init(initialDate: Date, onCancel: @escaping () -> Void, onSave: @escaping (Date) -> Void) {
        _draftDate = State(initialValue: ScheduleCalculator.alignToMinute(initialDate, roundingUp: false))
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        let now = Date()
        let aligned = ScheduleCalculator.alignToMinute(draftDate, roundingUp: false)
        let isValid = aligned >= ScheduleCalculator.minimumNextRun(after: now)
        let interval = AppModel.intervalText(model.config.settings.intervalMinutes)
        let morning = ScheduleCalculator.nextTimeOfDay(hour: 9, after: now)
        let night = ScheduleCalculator.nextTimeOfDay(hour: 23, after: now)

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("调整下次整理时间")
                    .font(.headline)
                Text("之后将从该时间起，每 \(interval) 重复整理。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            DatePicker("触发时间", selection: $draftDate, displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.compact)

            VStack(alignment: .leading, spacing: 6) {
                Text("快捷选择")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Button("15 分钟后") {
                        draftDate = ScheduleCalculator.defaultNextRun(from: Date(), intervalMinutes: 15)
                    }
                    Button("1 小时后") {
                        draftDate = ScheduleCalculator.defaultNextRun(from: Date(), intervalMinutes: 60)
                    }
                    Button(ScheduleFormatter.format(morning, relativeTo: now, includeToday: true)) {
                        draftDate = morning
                    }
                    Button(ScheduleFormatter.format(night, relativeTo: now, includeToday: true)) {
                        draftDate = night
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if !isValid {
                Label("请选择晚于当前的时间", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text("将于 \(ScheduleFormatter.format(aligned, relativeTo: now, includeToday: true)) 执行")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("按间隔重置") {
                    draftDate = ScheduleCalculator.defaultNextRun(
                        from: Date(),
                        intervalMinutes: model.config.settings.intervalMinutes
                    )
                }
                .help("按当前定时间隔从现在起重新计算")
                Spacer()
                Button("取消", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("确定") { onSave(aligned) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .padding(18)
        .frame(minWidth: 340)
    }
}

// MARK: - 预览

struct PreviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var plan: Result<SortPlan, Error>?

    var body: some View {
        Group {
            switch plan {
            case nil:
                ProgressView()
            case let .failure(error):
                ContentUnavailableView("无法扫描", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
            case let .success(p):
                content(p)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 标题行：不用 NavigationStack，避免它在左侧给“返回”按钮预留空白
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text("整理预览").font(.headline)
                Spacer()
                Button("重新扫描", systemImage: "arrow.clockwise", action: reload)
                    .help("重新扫描源目录")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 4)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("执行整理（\(moveCount) 个文件）") {
                    let p = try? plan?.get()
                    dismiss()
                    Task { await model.runNow(trigger: .manual, plan: p) }
                }
                .disabled(moveCount == 0 || model.isRunning)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .onAppear(perform: reload)
    }

    private var moveCount: Int { (try? plan?.get())?.moves.count ?? 0 }

    private func reload() { plan = model.makePlan() }

    private func content(_ p: SortPlan) -> some View {
        let rules = Dictionary(model.config.rules.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return Form {
            Section("将移动 \(p.moves.count) 个文件") {
                if p.moves.isEmpty { Text("没有需要移动的文件").foregroundStyle(.secondary) }
                ForEach(p.moves) { m in
                    LabeledContent {
                        Text("→ " + PathUtil.abbreviate(m.destinationDirectory)).truncationMode(.middle)
                    } label: {
                        Label {
                            Text(m.source.lastPathComponent)
                        } icon: {
                            if let r = rules[m.ruleID] { RuleIcon(icon: r.icon, color: r.color, size: 20) }
                        }
                    }
                }
            }
            let skippedFiles = p.skipped.filter { !$0.reason.isNotAFile }
            let notFiles = p.skipped.filter(\.reason.isNotAFile)
            if !skippedFiles.isEmpty {
                Section("跳过 \(skippedFiles.count) 个文件") {
                    ForEach(skippedFiles) { s in
                        LabeledContent(s.source.lastPathComponent,
                                       value: [s.ruleName, s.reason.title].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(s.reason == .destinationMissing || s.reason == .destinationInvalid ? .orange : .primary)
                    }
                }
            }
            if !notFiles.isEmpty {
                Section {
                    ForEach(notFiles) { s in
                        LabeledContent {
                            Text(s.reason.title)
                        } label: {
                            Label(s.source.lastPathComponent, systemImage: Self.symbol(for: s.reason))
                        }
                    }
                } header: {
                    Text("不处理的项目（\(notFiles.count)）")
                } footer: {
                    Text("只整理第一层的文件。子文件夹、应用程序包和替身不会被移动，需要时请在 Finder 中手动处理。")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private static func symbol(for reason: SkippedFile.Reason) -> String {
        switch reason {
        case .package: "app.dashed"
        case .alias: "arrow.up.right.square"
        case .destinationFolder: "folder.badge.gearshape"
        default: "folder"
        }
    }
}
