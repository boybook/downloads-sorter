import Foundation
import Observation
import ServiceManagement
import SorterCore
import AppKit

@Observable
@MainActor
final class AppModel {
    struct LastRun: Equatable, Sendable {
        let date: Date
        let summary: String
    }

    // MARK: 状态

    var config: AppConfig {
        didSet {
            guard config != oldValue else { return }
            saveConfig()
            guard !isSyncingSchedule else { return }
            if config.settings.autoRunEnabled != oldValue.settings.autoRunEnabled {
                handleAutoRunToggled()
            } else if config.settings.intervalMinutes != oldValue.settings.intervalMinutes {
                handleIntervalChanged()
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
    private(set) var lastRun: LastRun?
    private(set) var nextRunDate: Date?
    /// 从菜单栏点击“自定义时间…”时，在主窗口弹出调整下次整理时间的界面
    var presentNextRunEditor = false
    var lastError: String?
    /// 目录状态不会主动通知，切换页面、整理完成等时机手动刷新
    private(set) var fsTick = 0
    /// 跨天或系统时钟变更时递增，刷新“今天/昨天/明天”等相对时间文案
    private(set) var displayTick = 0

    let configStore: ConfigStore
    let logStore: LogStore
    private var timer: DispatchSourceTimer?
    private var scheduleGeneration: UInt64 = 0
    private var activityToken: NSObjectProtocol?
    private var isSyncingSchedule = false
    private var systemObservers: [NSObjectProtocol] = []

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
            lastRun = LastRun(date: last.date, summary: last.message ?? "")
        }
        installSystemObservers()
        reconcileSchedule(allowCatchUp: false)
        saveConfig()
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

    /// 读取当前时间并订阅 `displayTick`，确保跨天或时钟变更时视图重新格式化“昨天/今天/明天”
    var displayNow: Date {
        _ = displayTick
        return Date()
    }

    func formattedTime(_ date: Date, includeToday: Bool = false) -> String {
        ScheduleFormatter.format(date, relativeTo: displayNow, includeToday: includeToday)
    }

    /// 开关的说明：间隔与下次运行时间
    var autoRunDescription: String {
        let every = "每 \(Self.intervalText(config.settings.intervalMinutes))"
        guard autoRunEnabled else { return "定时整理已关闭（开启后\(every)整理一次）" }
        if let next = nextRunDate {
            return "定时整理已开启：\(every)，下次 \(formattedTime(next))"
        }
        return "定时整理已开启：\(every)"
    }

    /// 手动指定下次定时整理的触发时间（自动归零秒数并确保晚于当前时间）
    func setNextRunDate(_ date: Date) {
        let target = ScheduleCalculator.normalizedManualNextRun(date, now: Date())
        if !config.settings.autoRunEnabled {
            isSyncingSchedule = true
            config.settings.autoRunEnabled = true
            isSyncingSchedule = false
        }
        applyScheduledDate(target)
    }

    /// 把下次整理时间向后延后指定分钟数
    func snoozeNextRun(byMinutes minutes: Int) {
        guard config.settings.autoRunEnabled else { return }
        let target = ScheduleCalculator.snooze(currentNextRun: nextRunDate, byMinutes: minutes, now: Date())
        applyScheduledDate(target)
    }

    /// 按当前定时间隔从现在起重新计算下次整理时间
    func resetNextRunDateToInterval() {
        guard config.settings.autoRunEnabled else { return }
        let target = ScheduleCalculator.defaultNextRun(from: Date(), intervalMinutes: config.settings.intervalMinutes)
        applyScheduledDate(target)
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
            lastRun = LastRun(date: Date(), summary: result.summary)
            // 定时整理什么都没做时不写日志，避免每小时一条空记录
            let quiet = trigger == .scheduled && result.movedCount == 0 && result.failedCount == 0
            if !quiet { record(result.entries) }
            applyIconsToCreatedDirectories(result.entries, trigger: trigger)
        case let .failure(error):
            lastError = error.localizedDescription
            lastRun = LastRun(date: Date(), summary: "失败：\(error.localizedDescription)")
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

    private func installSystemObservers() {
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSystemWake() }
        }
        let clock = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleClockDidChange() }
        }
        let day = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayTick &+= 1 }
        }
        systemObservers = [wake, clock, day]
    }

    private func handleAutoRunToggled() {
        guard config.settings.autoRunEnabled else {
            cancelTimer()
            endActivityIfNeeded()
            nextRunDate = nil
            return
        }
        let now = Date()
        if let saved = config.settings.nextRunDate, saved > now {
            armTimer(for: saved)
        } else {
            let target = ScheduleCalculator.defaultNextRun(from: now, intervalMinutes: config.settings.intervalMinutes)
            applyScheduledDate(target)
        }
    }

    private func handleIntervalChanged() {
        guard config.settings.autoRunEnabled else {
            isSyncingSchedule = true
            config.settings.nextRunDate = nil
            isSyncingSchedule = false
            return
        }
        let target = ScheduleCalculator.defaultNextRun(from: Date(), intervalMinutes: config.settings.intervalMinutes)
        applyScheduledDate(target)
    }

    private func handleSystemWake() {
        displayTick &+= 1
        reconcileSchedule(allowCatchUp: true)
    }

    private func handleClockDidChange() {
        displayTick &+= 1
        reconcileSchedule(allowCatchUp: false)
    }

    /// 对账下次触发时间，确保永远严格晚于当前时间；系统唤醒且错过触发点时立即补跑一次。
    private func reconcileSchedule(allowCatchUp: Bool) {
        guard config.settings.autoRunEnabled else {
            cancelTimer()
            endActivityIfNeeded()
            nextRunDate = nil
            return
        }
        let now = Date()
        let result = ScheduleCalculator.reconcile(
            savedNextRun: config.settings.nextRunDate,
            now: now,
            intervalMinutes: config.settings.intervalMinutes
        )
        applyScheduledDate(result.nextRun)
        if allowCatchUp && result.missedDueRun {
            Task { await self.runNow(trigger: .scheduled) }
        }
    }

    private func applyScheduledDate(_ target: Date) {
        if config.settings.nextRunDate != target {
            isSyncingSchedule = true
            config.settings.nextRunDate = target
            isSyncingSchedule = false
        }
        armTimer(for: target)
    }

    /// 使用单次 wall-clock 定时器 + 禁止 App Nap（允许系统正常休眠），避免休眠或后台节流导致“下次”过期
    private func armTimer(for target: Date) {
        cancelTimer()
        guard config.settings.autoRunEnabled else {
            endActivityIfNeeded()
            nextRunDate = nil
            return
        }
        beginActivityIfNeeded()
        nextRunDate = target

        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        let delay = max(0, target.timeIntervalSinceNow)

        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(wallDeadline: .now() + delay, leeway: .milliseconds(500))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.handleTimerFired(generation: generation, scheduledFor: target)
            }
        }
        source.resume()
        timer = source
    }

    private func handleTimerFired(generation: UInt64, scheduledFor target: Date) {
        guard generation == scheduleGeneration, config.settings.autoRunEnabled else { return }
        let now = Date()
        let next = ScheduleCalculator.advance(
            from: target,
            now: now,
            intervalMinutes: config.settings.intervalMinutes
        )
        applyScheduledDate(next)
        displayTick &+= 1
        Task { await self.runNow(trigger: .scheduled) }
    }

    private func cancelTimer() {
        scheduleGeneration &+= 1
        timer?.cancel()
        timer = nil
    }

    private func beginActivityIfNeeded() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "按计划定时整理下载文件夹"
        )
    }

    private func endActivityIfNeeded() {
        guard let token = activityToken else { return }
        ProcessInfo.processInfo.endActivity(token)
        activityToken = nil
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
