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
                LabeledContent("定时整理") {
                    Text(model.autoRunEnabled ? "已开启" : "已关闭")
                        .foregroundStyle(model.autoRunEnabled ? .green : .secondary)
                }
                Picker("定时间隔", selection: $model.config.settings.intervalMinutes) {
                    ForEach([5, 15, 30, 60, 180, 360, 720, 1440], id: \.self) { m in
                        Text(AppModel.intervalText(m)).tag(m)
                    }
                }
                if let next = model.nextRunDate {
                    LabeledContent("下次整理") { Text(next, style: .time) }
                }
                Stepper("跳过 \(model.config.settings.minAgeMinutes) 分钟内修改过的文件",
                        value: $model.config.settings.minAgeMinutes, in: 0...1440)
                Toggle("整理时自动创建缺失的目标目录", isOn: $model.config.settings.autoCreateMissingDirectories)
                Toggle("新建目录时设置 Finder 文件夹图标", isOn: $model.config.settings.applyFolderIcons)
            } header: {
                Text(section.title)
            } footer: {
                Text("定时整理的开关在主窗口侧栏底部和菜单栏图标里。不自动创建目录时，目标目录不存在的文件会被跳过，可在规则页工具栏点“创建目录”。开启文件夹图标后，新建的目标文件夹会带上规则的图标和颜色；已存在的文件夹可在规则编辑器里手动应用。")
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
