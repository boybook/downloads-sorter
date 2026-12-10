import Foundation
import Observation
import ServiceManagement
import SorterCore
import AppKit

@Observable
@MainActor
final class AppModel {
    // MARK: 状态

    var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            saveConfig()
            if config.settings.autoRunEnabled != oldValue.settings.autoRunEnabled
                || config.settings.intervalMinutes != oldValue.settings.intervalMinutes {
                reschedule()
            }
        }
    }

    /// 主窗口当前页面
    var page: Page = .rules {
        didSet { if page != oldValue { Self.forgetSplitViewFrames() } }
    }

    /// 设置页是两栏、规则/日志页是三栏，但 AppKit 用同一个键自动保存分栏位置，
    /// 切页后新建的分栏视图会读到另一种结构留下的位置而错位。切页前清掉，让各页按自己的宽度布局。
    private static func forgetSplitViewFrames() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("NSSplitView Subview Frames main") {
            defaults.removeObject(forKey: key)
        }
    }
    /// 规则页中选中的规则；非 nil 时右侧显示规则编辑器
    var selectedRuleID: UUID?
    /// 日志页中选中的记录
    var selectedLogIDs = Set<UUID>()

    /// 新的在前
    private(set) var logs: [LogEntry] = []
    private(set) var isRunning = false
    private(set) var lastRun: (date: Date, summary: String)?
    private(set) var nextRunDate: Date?
    var lastError: String?
    /// 目录状态不会主动通知，切换页面、整理完成等时机手动刷新
    private(set) var fsTick = 0

    let configStore: ConfigStore
    let logStore: LogStore
    private var timer: Timer?

    var dataDirectory: URL { configStore.fileURL.deletingLastPathComponent() }

    /// 开发调试时可用环境变量 DOWNLOADS_SORTER_DATA_DIR 指向另一份配置和日志
    nonisolated static var dataDirectory: URL {
        ProcessInfo.processInfo.environment["DOWNLOADS_SORTER_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? ConfigStore.defaultDirectory
    }

    init(directory: URL = AppModel.dataDirectory) {
        configStore = ConfigStore(fileURL: directory.appendingPathComponent("config.json"))
        logStore = LogStore(fileURL: directory.appendingPathComponent("logs/operations.jsonl"))
        config = configStore.load()
        logs = Array(logStore.loadAll().reversed().prefix(5000))
        if let last = logs.first(where: { $0.kind == .runSummary }) {
            lastRun = (last.date, last.message ?? "")
        }
        saveConfig()
        reschedule()
    }

    // MARK: 派生信息

    var issues: [ConfigIssue] { _ = fsTick; return ConfigValidator.issues(for: config) }

    func directoryState(_ path: String) -> PathUtil.DirectoryState {
        _ = fsTick
        return PathUtil.state(of: path)
    }

    /// 启用规则中目标目录缺失的（按路径去重）
    var missingDestinations: [SortRule] {
        _ = fsTick
        var seen = Set<String>()
        return config.rules.filter {
            $0.isEnabled && PathUtil.state(of: $0.destination) == .missing
                && seen.insert(PathUtil.expand($0.destination).path).inserted
        }
    }

    var undoneIDs: Set<UUID> { Set(logs.compactMap { $0.kind == .undone ? $0.relatedID : nil }) }

    func canUndo(_ e: LogEntry) -> Bool {
        e.kind == .moved && !undoneIDs.contains(e.id)
            && e.destinationPath.map { FileManager.default.fileExists(atPath: $0) } == true
    }

    func refreshFileState() { fsTick &+= 1 }

    // MARK: 定时整理（全局开关）

    var autoRunEnabled: Bool {
        get { config.settings.autoRunEnabled }
        set { config.settings.autoRunEnabled = newValue }
    }

    static func intervalText(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时"
    }

    /// 开关的说明：间隔与下次运行时间
    var autoRunDescription: String {
        let every = "每 \(Self.intervalText(config.settings.intervalMinutes))"
        guard autoRunEnabled else { return "定时整理已关闭（开启后\(every)整理一次）" }
        if let next = nextRunDate {
            return "定时整理已开启：\(every)，下次 \(next.formatted(date: .omitted, time: .shortened))"
        }
        return "定时整理已开启：\(every)"
    }

    // MARK: 规则管理

    func addRule() -> SortRule {
        let base = config.settings.sourcePath
        var name = "新规则"
        var i = 2
        while config.rules.contains(where: { $0.name == name }) { name = "新规则 \(i)"; i += 1 }
        let rule = SortRule(name: name, icon: "folder", color: "blue", extensions: [], destination: "\(base)/\(name)")
        // 插在兜底规则之前，否则新规则永远不生效
        if let idx = config.rules.lastIndex(where: \.isCatchAll), idx == config.rules.count - 1 {
            config.rules.insert(rule, at: idx)
        } else {
            config.rules.append(rule)
        }
        return rule
    }

    func duplicateRule(_ id: UUID) -> SortRule? {
        guard let idx = config.rules.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = config.rules[idx]
        copy.id = UUID()
        copy.name += " 副本"
        copy.conditions = copy.conditions.map { MatchCondition(kind: $0.kind, value: $0.value) }
        config.rules.insert(copy, at: idx + 1)
        return copy
    }

    func deleteRules(_ ids: Set<UUID>) {
        config.rules.removeAll { ids.contains($0.id) }
    }

    func moveRules(from: IndexSet, to: Int) {
        config.rules.move(fromOffsets: from, toOffset: to)
    }

    /// 默认规则的归档位置；调试时可用 DOWNLOADS_SORTER_ARCHIVE_DIR 指到测试目录
    nonisolated static var archiveBase: String {
        ProcessInfo.processInfo.environment["DOWNLOADS_SORTER_ARCHIVE_DIR"] ?? AppConfig.defaultArchiveBase
    }

    func resetRulesToDefault() {
        config.rules = AppConfig.defaultRules(base: Self.archiveBase)
    }

    // MARK: 操作

    func createMissingDirectories() {
        let entries = SorterEngine().createMissingDirectories(for: config.rules)
        record(entries)
        applyIconsToCreatedDirectories(entries, trigger: .user)
        refreshFileState()
    }

    // MARK: Finder 文件夹图标

    /// 新建的目录按对应规则设置文件夹图标（设置里可关闭）
    private func applyIconsToCreatedDirectories(_ entries: [LogEntry], trigger: LogEntry.Trigger) {
        guard config.settings.applyFolderIcons else { return }
        // 比较前解析符号链接（/tmp 与 /private/tmp 等写法指向同一目录）
        func canonical(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        let created = Set(entries.filter { $0.kind == .createdDirectory }.compactMap(\.destinationPath).map(canonical))
        guard !created.isEmpty else { return }
        var done = Set<String>()
        for rule in config.rules {
            let path = canonical(PathUtil.expand(rule.destination).path)
            guard created.contains(path), done.insert(path).inserted else { continue }
            if !FolderIcon.apply(to: rule) {
                record([LogEntry(kind: .failed, trigger: trigger, destinationPath: path, ruleName: rule.name,
                                 message: "设置文件夹图标失败")])
            }
        }
    }

    /// 手动把规则图标应用到（已存在的）目标文件夹
    func applyFolderIcon(ruleID: UUID) {
        guard let rule = config.rules.first(where: { $0.id == ruleID }) else { return }
        if !FolderIcon.apply(to: rule) { lastError = "无法为“\(rule.name)”的目标文件夹设置图标。" }
    }

    func removeFolderIcon(ruleID: UUID) {
        guard let rule = config.rules.first(where: { $0.id == ruleID }) else { return }
        if !FolderIcon.remove(from: rule) { lastError = "无法还原“\(rule.name)”的目标文件夹图标。" }
    }

    func makePlan() -> Result<SortPlan, Error> {
        Result { try SorterEngine().plan(config: config) }
    }

    func runNow(trigger: LogEntry.Trigger = .manual, plan existing: SortPlan? = nil) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false; refreshFileState() }

        let config = self.config
        let outcome: Result<RunResult, Error> = await Task.detached(priority: .utility) {
            Result {
                let engine = SorterEngine()
                let plan = try existing ?? engine.plan(config: config)
                return engine.execute(plan, trigger: trigger)
            }
        }.value

        switch outcome {
        case let .success(result):
            lastError = nil
            lastRun = (Date(), result.summary)
            // 定时整理什么都没做时不写日志，避免每小时一条空记录
            let quiet = trigger == .scheduled && result.movedCount == 0 && result.failedCount == 0
            if !quiet { record(result.entries) }
            applyIconsToCreatedDirectories(result.entries, trigger: trigger)
        case let .failure(error):
            lastError = error.localizedDescription
            lastRun = (Date(), "失败：\(error.localizedDescription)")
            record([LogEntry(kind: .failed, trigger: trigger, message: error.localizedDescription)])
        }
    }

    func undo(_ ids: Set<UUID>) {
        let engine = SorterEngine()
        let targets = logs.filter { ids.contains($0.id) && canUndo($0) }
        record(targets.map(engine.undo))
        refreshFileState()
    }

    func clearLogs() {
        do {
            try logStore.clear()
            logs = []
        } catch { lastError = "清空日志失败：\(error.localizedDescription)" }
    }

    private func record(_ entries: [LogEntry]) {
        guard !entries.isEmpty else { return }
        do { try logStore.append(entries) } catch { lastError = "写入日志失败：\(error.localizedDescription)" }
        logs.insert(contentsOf: entries.reversed(), at: 0)
        if logs.count > 5000 { logs.removeLast(logs.count - 5000) }
    }

    private func saveConfig() {
        do { try configStore.save(config) } catch { lastError = "保存配置失败：\(error.localizedDescription)" }
    }

    // MARK: 定时

    private func reschedule() {
        timer?.invalidate()
        timer = nil
        nextRunDate = nil
        guard config.settings.autoRunEnabled else { return }
        let interval = TimeInterval(max(1, config.settings.intervalMinutes) * 60)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.nextRunDate = Date().addingTimeInterval(interval)
                await self.runNow(trigger: .scheduled)
            }
        }
        t.tolerance = min(60, interval * 0.1)
        RunLoop.main.add(t, forMode: .common)
        timer = t
        nextRunDate = t.fireDate
    }

    // MARK: 开机启动

    var launchAtLogin: Bool {
        get { _ = fsTick; return SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "设置开机启动失败：\(error.localizedDescription)"
            }
            refreshFileState()
        }
    }

    // MARK: Finder

    func revealInFinder(_ path: String) {
        let url = PathUtil.expand(path)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSSound.beep()
        }
    }

    func openFolder(_ path: String) {
        let url = PathUtil.expand(path)
        if !NSWorkspace.shared.open(url) { NSSound.beep() }
    }
}
