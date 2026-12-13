import SwiftUI
import AppKit
import SorterCore

@main
struct DownloadsSorterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("下载整理", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("整理") {
                Button("立即整理") { Task { await model.runNow() } }
                    .keyboardShortcut("r")
                    .disabled(model.isRunning)
                Button("创建缺失的目标目录") { model.createMissingDirectories() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(model.missingDestinations.isEmpty)
            }
            CommandGroup(after: .sidebar) {
                ForEach(Page.allCases) { page in
                    Button(page.title) { model.page = page }
                        .keyboardShortcut(page.shortcut, modifiers: .command)
                }
                Divider()
            }
        }

        Settings {
            SettingsPage()
                .environment(model)
                .frame(width: 680, height: 620)
        }

        MenuBarExtra {
            MenuBarContent().environment(model)
        } label: {
            if model.isRunning {
                Image(systemName: "arrow.triangle.2.circlepath")
            } else {
                Image(nsImage: MenuBarIcon.image)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 关掉窗口后继续在菜单栏运行，定时整理不中断
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = NotificationCenter.default
        // 关掉最后一个窗口：从 Dock 中隐藏，只保留菜单栏图标
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let closing = note.object as? NSWindow
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let others = NSApp.windows.filter { $0 !== closing && Self.isAppWindow($0) && $0.isVisible }
                    if others.isEmpty { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
        // 任一窗口重新出现：回到 Dock
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                if let w = note.object as? NSWindow, Self.isAppWindow(w), NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
            }
        }
    }

    /// 主窗口、设置窗口等普通窗口（排除菜单栏弹出的面板、菜单等）
    @MainActor
    static func isAppWindow(_ w: NSWindow) -> Bool {
        w.styleMask.contains(.titled) && !(w is NSPanel) && w.level == .normal
    }

    /// 从菜单栏打开窗口前调用：先回到 Dock，再激活
    @MainActor
    static func showInDock() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
}

enum Page: String, CaseIterable, Identifiable {
    case rules, logs, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rules: "分类规则"
        case .logs: "操作日志"
        case .settings: "设置"
        }
    }
    var icon: String {
        switch self {
        case .rules: "list.bullet.rectangle.portrait"
        case .logs: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
    var shortcut: KeyEquivalent {
        switch self {
        case .rules: "1"
        case .logs: "2"
        case .settings: "3"
        }
    }
}

// MARK: - 主窗口：左侧功能导航 / 中间内容 / 右侧检查器（规则页）

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var showPreview = false
    /// 三栏始终显示：默认 .automatic 时，空间紧张会让系统临时收起侧栏
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        Group {
            if model.page == .settings {
                // 设置页：两栏，各项按分组标题平铺
                NavigationSplitView(columnVisibility: $columns) {
                    sidebar
                } detail: {
                    SettingsPage()
                        .navigationTitle(model.page.title)
                        .navigationSubtitle(statusText)
                }
            } else {
                // 规则页、日志页：三栏，中间列表，右侧详情
                NavigationSplitView(columnVisibility: $columns) {
                    sidebar
                } content: {
                    Group {
                        switch model.page {
                        case .logs: LogsPage()
                        default: RulesPage()
                        }
                    }
                    .navigationTitle(model.page.title)
                    .navigationSubtitle(statusText)
                    // 宽度设在中间栏最外层：放在页面内部时，日志页会被 .searchable 包住而不生效
                    .navigationSplitViewColumnWidth(min: model.page == .logs ? 420 : 380,
                                                    ideal: model.page == .logs ? 520 : 500,
                                                    max: model.page == .logs ? 760 : 700)
                } detail: {
                    Group {
                        switch model.page {
                        case .logs: LogDetail()
                        default: RuleDetail()
                        }
                    }
                    .toolbar { rulesToolbar }
                }
            }
        }
        // 各页的分栏宽度设置只在分栏视图创建时生效；按页面整体重建，
        // 切换回来时才会和首次进入一样按各自的宽度布局（侧栏固定宽度，不会跳动）
        .id(model.page)
        .sheet(isPresented: $showPreview) { PreviewSheet().environment(model) }
        .sheet(isPresented: Binding(get: { model.presentNextRunEditor }, set: { model.presentNextRunEditor = $0 })) {
            NextRunEditorView(
                initialDate: model.nextRunDate
                    ?? ScheduleCalculator.defaultNextRun(from: Date(), intervalMinutes: model.config.settings.intervalMinutes),
                onCancel: { model.presentNextRunEditor = false }
            ) { chosen in
                model.setNextRunDate(chosen)
                model.presentNextRunEditor = false
            }
            .environment(model)
        }
        .alert("出错了", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("好") { model.lastError = nil }
        } message: {
            Text(model.lastError ?? "")
        }
        .onAppear {
            model.refreshFileState()
            // 调试模式（指定了数据目录）下启动即激活窗口；DOWNLOADS_SORTER_OPEN=rules|logs|settings|edit 打开对应页面
            let env = ProcessInfo.processInfo.environment
            if env["DOWNLOADS_SORTER_DATA_DIR"] != nil { NSApp.activate() }
            // 调试：DOWNLOADS_SORTER_SEQUENCE=logs,settings,toggle… 每 2 秒执行一步（切页，或 toggle 发送收起侧栏动作），用于复现布局问题
            if let seq = env["DOWNLOADS_SORTER_SEQUENCE"] {
                for (i, name) in seq.split(separator: ",").enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(i) * 2) {
                        if name == "toggle" {
                            // 与侧栏按钮相同的系统动作
                            NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                        } else if let p = Page(rawValue: String(name)) { model.page = p }
                    }
                }
            }
            if let open = env["DOWNLOADS_SORTER_OPEN"] {
                if open == "close-window" {
                    // 调试：2 秒后关闭主窗口，检查是否从 Dock 隐藏
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        NSApp.windows.first(where: AppDelegate.isAppWindow)?.performClose(nil)
                    }
                } else if open == "log" {
                    model.page = .logs
                } else if open == "preview" {
                    showPreview = true
                } else if open == "create-dirs" {
                    model.createMissingDirectories()
                } else if open == "settings-delayed" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.page = .settings }
                } else {
                    model.page = Page(rawValue: open) ?? .rules
                }
            }
        }
    }

    /// 左侧功能导航（两种分栏结构共用，固定宽度，切换页面时不跳动）
    private var sidebar: some View {
        List(selection: Binding(get: { model.page }, set: { if let p = $0 { model.page = p } })) {
            ForEach(Page.allCases) { page in
                Label(page.title, systemImage: page.icon)
                    .badge(page == .rules ? problemCount : 0)
                    .tag(page)
            }
        }
        // 固定宽度：各页分栏结构不同，给范围的话切页后侧栏宽度会不一致
        .navigationSplitViewColumnWidth(200)
        .safeAreaInset(edge: .bottom) { AutoRunSwitch() }
    }

    /// 规则页右上角：创建目录（按需）+ 预览 / 立即整理；日志、设置页不显示
    @ToolbarContentBuilder
    private var rulesToolbar: some ToolbarContent {
        if model.page == .rules {
            // 先放一个弹性间隔，把按钮推到窗口右上角
            ToolbarSpacer(.flexible, placement: .primaryAction)
            let missing = model.missingDestinations.count
            if missing > 0 {
                ToolbarItem(placement: .primaryAction) {
                    Button("创建目录（\(missing)）", systemImage: "folder.badge.plus") { model.createMissingDirectories() }
                        .labelStyle(.titleAndIcon)
                        .help(model.missingDestinations.map { PathUtil.expand($0.destination).path }.joined(separator: "\n"))
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("预览", systemImage: "eye") { showPreview = true }
                    .help("预览会移动哪些文件")
                Button("立即整理", systemImage: "play.fill") { Task { await model.runNow() } }
                    .disabled(model.isRunning)
                    .help("立即整理（⌘R）")
            }
        } else if model.page == .logs {
            // 日志页右栏只有搜索框：先放一个固定间隔，避免搜索框把中间栏按钮后的间距挤窄
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }

    private var problemCount: Int {
        let ruleIDs = Set(model.issues.filter { $0.severity == .error }.compactMap(\.ruleID))
            .union(model.missingDestinations.map(\.id))
        return ruleIDs.count
    }

    private var statusText: String {
        if model.isRunning { return "正在整理…" }
        let auto: String
        if model.autoRunEnabled, let next = model.nextRunDate {
            auto = "下次定时整理 \(model.formattedTime(next))"
        } else {
            auto = model.autoRunEnabled ? "定时整理已开启" : "定时整理已关闭"
        }
        guard let last = model.lastRun else { return "还没有整理过 · \(auto)" }
        return "上次整理 \(model.formattedTime(last.date)) · \(auto)"
    }
}

/// 侧栏底部的全局“定时整理”开关
struct AutoRunSwitch: View {
    @Environment(AppModel.self) private var model
    @State private var showNextRunEditor = false

    var body: some View {
        @Bindable var model = model
        HStack {
            Button {
                if model.autoRunEnabled { showNextRunEditor = true }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("定时整理")
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                } icon: {
                    Image(systemName: "timer")
                        .foregroundStyle(model.autoRunEnabled ? Color.accentColor : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.autoRunEnabled)
            .help(model.autoRunEnabled ? "\(model.autoRunDescription)（点击调整下次时间）" : model.autoRunDescription)
            .popover(isPresented: $showNextRunEditor, arrowEdge: .trailing) {
                if let next = model.nextRunDate {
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
            Spacer(minLength: 8)
            Toggle("定时整理", isOn: $model.autoRunEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var detail: String {
        guard model.autoRunEnabled else { return "已关闭" }
        let every = "每 \(AppModel.intervalText(model.config.settings.intervalMinutes))"
        guard let next = model.nextRunDate else { return every }
        return "\(every) · \(model.formattedTime(next))"
    }
}

// MARK: - 菜单栏

struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let last = model.lastRun {
            Text("上次：\(model.formattedTime(last.date))  \(last.summary)")
        }
        if let next = model.nextRunDate {
            Text("下次：\(model.formattedTime(next))")
        }
        let missing = model.missingDestinations.count
        if missing > 0 { Text("\(missing) 个目标目录不存在") }
        Divider()
        @Bindable var model = model
        Toggle("定时整理（每 \(AppModel.intervalText(model.config.settings.intervalMinutes))）", isOn: $model.autoRunEnabled)
        if model.autoRunEnabled {
            Menu("调整下次整理时间") {
                Button("延后 15 分钟") { model.snoozeNextRun(byMinutes: 15) }
                Button("延后 1 小时") { model.snoozeNextRun(byMinutes: 60) }
                Button("按当前间隔重新计时") { model.resetNextRunDateToInterval() }
                Divider()
                Button("自定义时间…") {
                    model.presentNextRunEditor = true
                    AppDelegate.showInDock()
                    openWindow(id: "main")
                }
            }
        }
        Button(model.isRunning ? "正在整理…" : "立即整理") { Task { await model.runNow() } }
            .disabled(model.isRunning)
        if missing > 0 {
            Button("创建缺失的目标目录") { model.createMissingDirectories() }
        }
        Button("打开下载目录") { model.openFolder(model.config.settings.sourcePath) }
        Divider()
        ForEach(Page.allCases) { page in
            Button("\(page.title)…") {
                model.page = page
                AppDelegate.showInDock()
                openWindow(id: "main")
            }
        }
        Divider()
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
