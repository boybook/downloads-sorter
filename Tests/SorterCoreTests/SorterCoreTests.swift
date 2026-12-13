import XCTest
@testable import SorterCore

final class SorterCoreTests: XCTestCase {
    var root: URL!
    var src: URL!
    let fm = FileManager.default
    let old = Date(timeIntervalSinceNow: -86_400)

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("sorter-tests-\(UUID().uuidString)")
        src = root.appendingPathComponent("Downloads")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    @discardableResult
    func file(_ name: String, in dir: URL? = nil, bytes: Int = 1, date: Date? = nil) throws -> URL {
        let url = (dir ?? src).appendingPathComponent(name)
        try Data(repeating: 0, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: date ?? old], ofItemAtPath: url.path)
        return url
    }

    func config(_ rules: [SortRule], autoCreate: Bool = true) -> AppConfig {
        var s = SorterSettings()
        s.sourcePath = src.path
        s.autoCreateMissingDirectories = autoCreate
        return AppConfig(rules: rules, settings: s)
    }

    func dest(_ n: String) -> String { src.appendingPathComponent(n).path }

    // MARK: 匹配

    func testExtensionMatchingIsCaseInsensitiveAndSupportsCompoundSuffix() {
        var m = RuleMatcher(rules: [
            SortRule(name: "tgz", extensions: ["tar.gz"], destination: "/x"),
            SortRule(name: "img", extensions: [".PNG", "*.jpg"], destination: "/x"),
        ])
        var a = FileFacts(name: "Photo.png", size: 1); XCTAssertEqual(m.match(&a)?.name, "img")
        var b = FileFacts(name: "x.TAR.GZ", size: 1); XCTAssertEqual(m.match(&b)?.name, "tgz")
        var c = FileFacts(name: "png", size: 1); XCTAssertNil(m.match(&c), "没有文件名主体时不算后缀")
        var d = FileFacts(name: "a.gz", size: 1); XCTAssertNil(m.match(&d))
    }

    func testOrderPriorityDisabledRulesAndConditions() {
        let screenshots = SortRule(name: "截图", extensions: ["png"],
                                   conditions: [.init(kind: .nameContains, value: "screenshot")], destination: "/x")
        let big = SortRule(name: "大文件", conditions: [.init(kind: .sizeGreaterMB, value: "1")], destination: "/x")
        let images = SortRule(name: "图片", extensions: ["png"], destination: "/x")
        var off = SortRule(name: "停用", extensions: ["png"], destination: "/x"); off.isEnabled = false
        var m = RuleMatcher(rules: [off, screenshots, big, images])

        var f1 = FileFacts(name: "Screenshot 2026.png", size: 10); XCTAssertEqual(m.match(&f1)?.name, "截图")
        var f2 = FileFacts(name: "cat.png", size: 2_000_000); XCTAssertEqual(m.match(&f2)?.name, "大文件")
        var f3 = FileFacts(name: "cat.png", size: 10); XCTAssertEqual(m.match(&f3)?.name, "图片")
    }

    func testAnyLogicRegexAndSourceURL() {
        let rule = SortRule(name: "github", conditions: [
            .init(kind: .sourceURLContains, value: "github.com"),
            .init(kind: .nameRegex, value: "^release-\\d+"),
        ], logic: .any, destination: "/x")
        var m = RuleMatcher(rules: [rule])
        var a = FileFacts(name: "foo.zip", size: 1, sourceURLs: { ["https://GitHub.com/x/y"] })
        XCTAssertNotNil(m.match(&a))
        var b = FileFacts(name: "Release-12.zip", size: 1)
        XCTAssertNotNil(m.match(&b))
        var c = FileFacts(name: "foo.zip", size: 1, sourceURLs: { ["https://example.com"] })
        XCTAssertNil(m.match(&c))
    }

    func testSourceURLIsOnlyReadWhenNeeded() {
        var reads = 0
        var m = RuleMatcher(rules: [SortRule(name: "a", extensions: ["png"], destination: "/x")])
        var f = FileFacts(name: "a.png", size: 1, sourceURLs: { reads += 1; return [] })
        _ = m.match(&f)
        XCTAssertEqual(reads, 0)
    }

    // MARK: 计划与执行

    func testPlanSkipsDirsHiddenInProgressNewAndUnmatched() throws {
        try fm.createDirectory(at: src.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try file(".hidden.png")
        try file("a.crdownload")
        try file("fresh.png", date: Date())
        try file("x.unknown")
        try file("ok.png")
        let plan = try SorterEngine().plan(config: config([SortRule(name: "图片", extensions: ["png"], destination: dest("图片"))]))
        XCTAssertEqual(plan.moves.map(\.source.lastPathComponent), ["ok.png"])
        let reasons = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.source.lastPathComponent, $0.reason) })
        XCTAssertEqual(reasons, ["sub": .folder, "a.crdownload": .inProgress, "fresh.png": .tooNew, "x.unknown": .noMatch])
    }

    func testMissingDestinationIsSkippedUnlessAutoCreate() throws {
        try file("a.png")
        let rules = [SortRule(name: "图片", extensions: ["png"], destination: dest("图片"))]
        let p1 = try SorterEngine().plan(config: config(rules, autoCreate: false))
        XCTAssertEqual(p1.moves.count, 0)
        XCTAssertEqual(p1.skipped.first?.reason, .destinationMissing)

        let p2 = try SorterEngine().plan(config: config(rules, autoCreate: true))
        let r = SorterEngine().execute(p2, trigger: .manual)
        XCTAssertEqual(r.movedCount, 1)
        XCTAssertEqual(r.entries.map(\.kind), [.createdDirectory, .moved, .runSummary])
        XCTAssertTrue(fm.fileExists(atPath: dest("图片/a.png")))
    }

    func testDestinationEqualToSourceIsSkipped() throws {
        try file("a.png")
        let plan = try SorterEngine().plan(config: config([SortRule(name: "x", extensions: ["png"], destination: src.path + "/")]))
        XCTAssertEqual(plan.skipped.first?.reason, .alreadyInDestination)
    }

    func testNameConflictsGetNumberedAndNothingIsOverwritten() throws {
        let d = src.appendingPathComponent("压缩包")
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        try file("a.tar.gz", in: d, bytes: 7)
        try file("a.tar.gz", bytes: 3)
        try file("b.zip")
        try file("b.zip", in: d)
        try file("b (1).zip", in: d)
        let rules = [SortRule(name: "压缩包", extensions: ["zip", "tar.gz"], destination: d.path)]
        let r = SorterEngine().execute(try SorterEngine().plan(config: config(rules)), trigger: .manual)
        XCTAssertEqual(r.movedCount, 2)
        XCTAssertEqual(try Data(contentsOf: d.appendingPathComponent("a.tar.gz")).count, 7)
        XCTAssertEqual(try Data(contentsOf: d.appendingPathComponent("a (1).tar.gz")).count, 3)
        XCTAssertTrue(fm.fileExists(atPath: d.appendingPathComponent("b (2).zip").path))
    }

    func testStalePlanDoesNotFailHard() throws {
        let f = try file("a.png")
        let rules = [SortRule(name: "图片", extensions: ["png"], destination: dest("图片"))]
        let plan = try SorterEngine().plan(config: config(rules))
        try fm.removeItem(at: f)
        let r = SorterEngine().execute(plan, trigger: .scheduled)
        XCTAssertEqual(r.failedCount, 1)
        XCTAssertEqual(r.entries.first?.message, "源文件已不存在")
    }

    func testUndoMovesFileBackAndRefusesToOverwrite() throws {
        try file("a.png")
        let rules = [SortRule(name: "图片", extensions: ["png"], destination: dest("图片"))]
        let engine = SorterEngine()
        let moved = engine.execute(try engine.plan(config: config(rules)), trigger: .manual).entries.first { $0.kind == .moved }!

        let undone = engine.undo(moved)
        XCTAssertEqual(undone.kind, .undone)
        XCTAssertEqual(undone.relatedID, moved.id)
        XCTAssertTrue(fm.fileExists(atPath: dest("a.png")))

        let again = engine.undo(moved)
        XCTAssertEqual(again.kind, .failed)
    }

    func testCreateMissingDirectoriesOnlyForEnabledRulesAndDeduplicates() {
        var off = SortRule(name: "off", destination: dest("off")); off.isEnabled = false
        let rules = [SortRule(name: "a", destination: dest("A")), SortRule(name: "b", destination: dest("A")), off]
        let entries = SorterEngine().createMissingDirectories(for: rules)
        XCTAssertEqual(entries.map(\.kind), [.createdDirectory])
        XCTAssertFalse(fm.fileExists(atPath: dest("off")))
    }

    // MARK: 校验与持久化

    func testValidatorFindsShadowedRulesAndBadInput() {
        let cfg = AppConfig(rules: [
            SortRule(name: "图片", extensions: ["png"], destination: "/tmp/a"),
            SortRule(name: "重复", extensions: ["png"], destination: "relative/path"),
            SortRule(name: "全部", destination: "/tmp/b"),
            SortRule(name: "坏正则", conditions: [.init(kind: .nameRegex, value: "(")], destination: "/tmp/c"),
        ])
        let msgs = ConfigValidator.issues(for: cfg).map(\.message)
        XCTAssertTrue(msgs.contains { $0.contains("排在它后面的规则不会生效") })
        XCTAssertTrue(msgs.contains { $0.contains(".png 已被前面的「图片」匹配") })
        XCTAssertTrue(msgs.contains { $0.contains("不是有效的绝对路径") })
        XCTAssertTrue(msgs.contains { $0.contains("正则表达式无效") })
        XCTAssertTrue(ConfigValidator.issues(for: .makeDefault()).isEmpty, "默认配置不应有问题")
    }

    func testLogStoreRoundTripRotationAndBadLines() throws {
        let url = root.appendingPathComponent("logs/operations.jsonl")
        let store = LogStore(fileURL: url, maxBytes: 400)
        let e = LogEntry(kind: .moved, trigger: .manual, fileName: "中文 文件.png", sourcePath: "/a/b")
        try store.append([e])
        let h = try FileHandle(forWritingTo: url); try h.seekToEnd(); try h.write(contentsOf: Data("not json\n".utf8)); try h.close()
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1, "坏行应被跳过")
        XCTAssertEqual(loaded.first?.id, e.id)
        XCTAssertEqual(loaded.first?.fileName, e.fileName)
        XCTAssertEqual(loaded.first!.date.timeIntervalSince1970, e.date.timeIntervalSince1970, accuracy: 0.001)

        for _ in 0..<5 { try store.append([LogEntry(kind: .runSummary, trigger: .scheduled, message: String(repeating: "x", count: 100))]) }
        let files = try fm.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertGreaterThan(files.count, 1, "超过上限应归档")
    }

    func testConfigStoreToleratesMissingFieldsAndBacksUpCorruptFile() throws {
        let url = root.appendingPathComponent("config.json")
        try Data(#"{"rules":[{"name":"x","destination":"/tmp/x"}]}"#.utf8).write(to: url)
        let cfg = ConfigStore(fileURL: url).load()
        XCTAssertEqual(cfg.rules.first?.icon, "folder")
        XCTAssertEqual(cfg.settings.sourcePath, "~/Downloads")

        try Data("{garbage".utf8).write(to: url)
        XCTAssertEqual(ConfigStore(fileURL: url).load().rules.map(\.name), AppConfig.makeDefault().rules.map(\.name))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: root.path).contains { $0.contains("broken") })
    }

    func testDefaultRulesClassifyCommonDownloads() {
        var matcher = RuleMatcher(rules: AppConfig.defaultRules(base: "/tmp/x"))
        let cases: [(String, String)] = [
            ("截屏2026-12-01 10.00.00.png", "截图与录屏"),
            ("屏幕快照 2019-01-01 下午3.00.00.png", "截图与录屏"),
            ("Screenshot 2026-01-01 at 10.00.00.png", "截图与录屏"),
            ("Screen Recording 2026-01-01.mov", "截图与录屏"),
            ("CleanShot 2026-01-01.png", "截图与录屏"),
            ("dzfp_25312000000123456789_发票.pdf", "票据"),
            ("电子发票.ofd", "票据"),
            ("Invoice-ABC-001.PDF", "票据"),
            ("滴滴出行行程单.pdf", "票据"),
            ("论文.pdf", "文档"),
            ("合同.ofd", "文档"),
            ("photo.JPG", "图片"),
            ("IMG_0001.HEIC", "图片"),
            ("DSC0001.ARW", "图片"),
            ("poster.psd", "设计素材"),
            ("part.stl", "设计素材"),
            ("Xcode_26.xip", "安装包"),
            ("Setup.exe", "安装包"),
            ("ubuntu-24.04.iso", "安装包"),
            ("node-v22.tar.gz", "压缩包"),
            ("backup.tar.zst", "压缩包"),
            ("files.7z", "压缩包"),
            ("movie.mkv", "影音"),
            ("movie.zh.srt", "影音"),
            ("stream.ts", "影音"),
            ("song.flac", "影音"),
            ("report.docx", "文档"),
            ("data.xlsx", "文档"),
            ("export.csv", "文档"),
            ("slides.key", "文档"),
            ("book.epub", "文档"),
            ("Inter.woff2", "设计素材"),
            ("main.swift", "代码"),
            ("config.yaml", "代码"),
            ("weird.xyz", "其他"),
            ("README", "其他"),
        ]
        for (name, expected) in cases {
            var facts = FileFacts(name: name, size: 10)
            XCTAssertEqual(matcher.match(&facts)?.name, expected, name)
        }
    }

    func testDefaultRulesHaveNoDuplicateExtensionsWithinRules() {
        for rule in AppConfig.defaultRules() {
            XCTAssertEqual(Set(rule.extensions).count, rule.extensions.count, "「\(rule.name)」有重复后缀")
            XCTAssertTrue(rule.extensions.allSatisfy { $0 == SortRule.normalizeExtension($0) }, rule.name)
        }
    }

    func testDefaultRulesArchiveIntoDocuments() {
        let rules = AppConfig.defaultRules()
        XCTAssertTrue(rules.allSatisfy { $0.destination == "~/Documents/下载归档/\($0.name)" })
        XCTAssertTrue(PathUtil.expand(rules[0].destination).path.hasSuffix("/Documents/下载归档/截图与录屏"))
    }

    func testPlanListsFoldersPackagesAndAliasesWithoutMovingThem() throws {
        try fm.createDirectory(at: src.appendingPathComponent("解压的项目"), withIntermediateDirectories: true)
        try fm.createDirectory(at: src.appendingPathComponent("Some.app/Contents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: src.appendingPathComponent("big.zip.download"), withIntermediateDirectories: true)
        try fm.createDirectory(at: src.appendingPathComponent("图片"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: src.appendingPathComponent("链接"), withDestinationURL: root)
        try file("ok.png")
        let rule = SortRule(name: "图片", extensions: ["png"], destination: src.appendingPathComponent("图片").path)
        var settings = config([rule])
        settings.settings.ignoredExtensions = ["download"]
        let plan = try SorterEngine().plan(config: settings)
        XCTAssertEqual(plan.moves.map(\.source.lastPathComponent), ["ok.png"])
        let reasons = Dictionary(uniqueKeysWithValues: plan.skipped.map { ($0.source.lastPathComponent, $0.reason) })
        XCTAssertEqual(reasons, ["解压的项目": .folder, "Some.app": .package, "big.zip.download": .inProgress,
                                 "图片": .destinationFolder, "链接": .alias])
        XCTAssertTrue([SkippedFile.Reason.folder, .package, .alias, .destinationFolder].allSatisfy(\.isNotAFile))
        XCTAssertFalse(SkippedFile.Reason.inProgress.isNotAFile)
    }

    // MARK: 定时调度与展示

    private func makeCalendar(timeZone id: String = "Asia/Shanghai") -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: id)!
        return cal
    }

    private func makeDate(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ s: Int = 0,
                          calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
    }

    func testScheduleDefaultAndManualNormalization() {
        let cal = makeCalendar()
        let now = makeDate(2026, 12, 14, 7, 38, 31, calendar: cal)

        // 默认下次时间对齐到整分钟且不少于间隔
        XCTAssertEqual(ScheduleCalculator.defaultNextRun(from: now, intervalMinutes: 5),
                       makeDate(2026, 12, 14, 7, 44, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.defaultNextRun(from: makeDate(2026, 12, 14, 7, 38, 0, calendar: cal),
                                                         intervalMinutes: 5),
                       makeDate(2026, 12, 14, 7, 43, 0, calendar: cal))

        // 手动选择过去或当前分钟时，钳制到严格晚于当前的下一整分钟
        let past = makeDate(2026, 12, 14, 7, 30, 0, calendar: cal)
        let sameMinute = makeDate(2026, 12, 14, 7, 38, 50, calendar: cal)
        let expectedMin = makeDate(2026, 12, 14, 7, 39, 0, calendar: cal)
        XCTAssertEqual(ScheduleCalculator.normalizedManualNextRun(past, now: now), expectedMin)
        XCTAssertEqual(ScheduleCalculator.normalizedManualNextRun(sameMinute, now: now), expectedMin)

        // 手动选择未来时间：归零秒数并保留指定时间点
        let tonight = makeDate(2026, 12, 14, 23, 0, 42, calendar: cal)
        XCTAssertEqual(ScheduleCalculator.normalizedManualNextRun(tonight, now: now),
                       makeDate(2026, 12, 14, 23, 0, 0, calendar: cal))
    }

    func testScheduleAdvancePreservesPhaseAcrossNormalFireJitterAndSleep() {
        let cal = makeCalendar()
        let anchor = makeDate(2026, 12, 14, 10, 5, 0, calendar: cal)

        // 5 分钟周期：准点触发、略早抖动、以及休眠跳过多轮
        XCTAssertEqual(ScheduleCalculator.advance(from: anchor, now: makeDate(2026, 12, 14, 10, 5, 0, calendar: cal),
                                                  intervalMinutes: 5, calendar: cal),
                       makeDate(2026, 12, 14, 10, 10, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.advance(from: anchor, now: anchor.addingTimeInterval(-0.2),
                                                  intervalMinutes: 5, calendar: cal),
                       makeDate(2026, 12, 14, 10, 10, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.advance(from: anchor, now: makeDate(2026, 12, 14, 10, 23, 10, calendar: cal),
                                                  intervalMinutes: 5, calendar: cal),
                       makeDate(2026, 12, 14, 10, 25, 0, calendar: cal))

        // 24 小时周期：保持用户指定的 23:00 锚点
        let nightly = makeDate(2026, 12, 10, 23, 0, 0, calendar: cal)
        XCTAssertEqual(ScheduleCalculator.advance(from: nightly, now: makeDate(2026, 12, 14, 9, 0, 0, calendar: cal),
                                                  intervalMinutes: 1440, calendar: cal),
                       makeDate(2026, 12, 14, 23, 0, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.advance(from: nightly, now: makeDate(2026, 12, 14, 23, 0, 1, calendar: cal),
                                                  intervalMinutes: 1440, calendar: cal),
                       makeDate(2026, 12, 15, 23, 0, 0, calendar: cal))

        // 24 小时周期跨夏令时：依然保持当地时间 23:00
        let dstCal = makeCalendar(timeZone: "America/Los_Angeles")
        let beforeDST = makeDate(2026, 3, 7, 23, 0, 0, calendar: dstCal)
        let afterDST = ScheduleCalculator.advance(from: beforeDST, now: beforeDST.addingTimeInterval(1),
                                                  intervalMinutes: 1440, calendar: dstCal)
        XCTAssertEqual(afterDST, makeDate(2026, 3, 8, 23, 0, 0, calendar: dstCal))
    }

    func testScheduleReconcileSnoozeAndNextTimeOfDay() {
        let cal = makeCalendar()
        let now = makeDate(2026, 12, 14, 10, 12, 20, calendar: cal)

        let fresh = ScheduleCalculator.reconcile(savedNextRun: nil, now: now, intervalMinutes: 5, calendar: cal)
        XCTAssertFalse(fresh.missedDueRun)
        XCTAssertEqual(fresh.nextRun, makeDate(2026, 12, 14, 10, 18, 0, calendar: cal))

        let future = makeDate(2026, 12, 14, 23, 0, 0, calendar: cal)
        let kept = ScheduleCalculator.reconcile(savedNextRun: future, now: now, intervalMinutes: 1440, calendar: cal)
        XCTAssertFalse(kept.missedDueRun)
        XCTAssertEqual(kept.nextRun, future)

        let stale = makeDate(2026, 12, 14, 10, 5, 0, calendar: cal)
        let caughtUp = ScheduleCalculator.reconcile(savedNextRun: stale, now: now, intervalMinutes: 5, calendar: cal)
        XCTAssertTrue(caughtUp.missedDueRun)
        XCTAssertEqual(caughtUp.nextRun, makeDate(2026, 12, 14, 10, 15, 0, calendar: cal))
        XCTAssertGreaterThan(caughtUp.nextRun, now)

        // 延后
        XCTAssertEqual(ScheduleCalculator.snooze(currentNextRun: future, byMinutes: 60, now: now),
                       makeDate(2026, 12, 15, 0, 0, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.snooze(currentNextRun: stale, byMinutes: 15, now: now),
                       makeDate(2026, 12, 14, 10, 28, 0, calendar: cal))

        // 快捷整点
        XCTAssertEqual(ScheduleCalculator.nextTimeOfDay(hour: 23, after: now, calendar: cal),
                       makeDate(2026, 12, 14, 23, 0, 0, calendar: cal))
        XCTAssertEqual(ScheduleCalculator.nextTimeOfDay(hour: 9, after: now, calendar: cal),
                       makeDate(2026, 12, 15, 9, 0, 0, calendar: cal))
    }

    func testScheduleFormatterIncludesDayWhenNotToday() {
        let cal = makeCalendar()
        let locale = Locale(identifier: "zh_CN_POSIX")
        let now = makeDate(2026, 12, 14, 10, 0, 0, calendar: cal)

        let today = makeDate(2026, 12, 14, 23, 5, 0, calendar: cal)
        let tomorrow = makeDate(2026, 12, 15, 8, 30, 0, calendar: cal)
        let yesterday = makeDate(2026, 12, 13, 21, 15, 0, calendar: cal)
        let later = makeDate(2026, 12, 20, 9, 0, 0, calendar: cal)
        let nextYear = makeDate(2027, 1, 2, 9, 0, 0, calendar: cal)

        XCTAssertEqual(ScheduleFormatter.format(today, relativeTo: now, includeToday: false, calendar: cal, locale: locale), "23:05")
        XCTAssertEqual(ScheduleFormatter.format(today, relativeTo: now, includeToday: true, calendar: cal, locale: locale), "今天 23:05")
        XCTAssertEqual(ScheduleFormatter.format(tomorrow, relativeTo: now, calendar: cal, locale: locale), "明天 8:30")
        XCTAssertEqual(ScheduleFormatter.format(yesterday, relativeTo: now, calendar: cal, locale: locale), "昨天 21:15")
        XCTAssertEqual(ScheduleFormatter.format(later, relativeTo: now, calendar: cal, locale: locale), "12月20日 9:00")
        XCTAssertEqual(ScheduleFormatter.format(nextYear, relativeTo: now, calendar: cal, locale: locale), "2027年1月2日 9:00")
    }

    func testConfigStorePersistsNextRunDateAndLoadsLegacyConfig() throws {
        let url = root.appendingPathComponent("schedule-config.json")
        let store = ConfigStore(fileURL: url)
        var cfg = AppConfig.makeDefault()
        cfg.settings.autoRunEnabled = true
        cfg.settings.intervalMinutes = 1440
        let target = makeDate(2026, 12, 14, 23, 0, 0, calendar: makeCalendar())
        cfg.settings.nextRunDate = target

        try store.save(cfg)
        let reloaded = store.load()
        XCTAssertEqual(reloaded.settings.autoRunEnabled, true)
        XCTAssertEqual(reloaded.settings.intervalMinutes, 1440)
        XCTAssertNotNil(reloaded.settings.nextRunDate)
        XCTAssertEqual(reloaded.settings.nextRunDate!.timeIntervalSince1970, target.timeIntervalSince1970, accuracy: 0.001)
    }
}
