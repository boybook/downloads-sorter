import Foundation

// MARK: - 计划

public struct PlannedMove: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let source: URL
    public let destinationDirectory: URL
    public let ruleID: UUID
    public let ruleName: String
}

public struct SkippedFile: Identifiable, Hashable, Sendable {
    public enum Reason: String, Sendable {
        case tooNew, inProgress, noMatch, destinationMissing, destinationInvalid, alreadyInDestination
        /// 不是普通文件的项目：只列出，从不移动
        case folder, package, alias, destinationFolder

        public var title: String {
            switch self {
            case .tooNew: "刚下载不久"
            case .inProgress: "仍在下载"
            case .noMatch: "没有匹配的规则"
            case .destinationMissing: "目标目录不存在"
            case .destinationInvalid: "目标路径无效"
            case .alreadyInDestination: "目标就是源目录"
            case .folder: "文件夹"
            case .package: "应用程序或文件包"
            case .alias: "替身"
            case .destinationFolder: "规则的目标文件夹"
            }
        }

        /// 是否属于“不处理的项目”（文件夹、包、替身），而不是被跳过的普通文件
        public var isNotAFile: Bool {
            switch self {
            case .folder, .package, .alias, .destinationFolder: true
            default: false
            }
        }
    }

    public let id = UUID()
    public let source: URL
    public let reason: Reason
    public let ruleName: String?
}

public struct SortPlan: Sendable {
    public let sourceDirectory: URL
    public let moves: [PlannedMove]
    public let skipped: [SkippedFile]
}

public struct RunResult: Sendable {
    public let runID: UUID
    public let entries: [LogEntry]
    public let movedCount: Int
    public let failedCount: Int
    public let skippedMissingCount: Int
    public let summary: String
}

public enum SorterError: LocalizedError {
    case sourceUnreadable(String, String)
    public var errorDescription: String? {
        switch self {
        case let .sourceUnreadable(path, reason): "无法读取源目录 \(path)：\(reason)"
        }
    }
}

// MARK: - 引擎

public struct SorterEngine {
    public var fileManager: FileManager
    public var sourceURLReader: (URL) -> [String]

    public init(fileManager: FileManager = .default,
                sourceURLReader: @escaping (URL) -> [String] = FileFacts.whereFroms(of:)) {
        self.fileManager = fileManager
        self.sourceURLReader = sourceURLReader
    }

    /// 扫描源目录第一层普通文件，生成移动计划（不改动任何文件）。
    /// 子文件夹、应用程序包和替身不会被移动，但会列入 skipped，方便在预览里看到。
    public func plan(config: AppConfig, now: Date = Date()) throws -> SortPlan {
        let source = PathUtil.expand(config.settings.sourcePath)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey,
                                      .contentModificationDateKey, .fileSizeKey]
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles])
        } catch {
            throw SorterError.sourceUnreadable(PathUtil.abbreviate(source), error.localizedDescription)
        }

        let ignored = Set(config.settings.ignoredExtensions.map(SortRule.normalizeExtension))
        let cutoff = now.addingTimeInterval(-Double(config.settings.minAgeMinutes) * 60)
        var matcher = RuleMatcher(rules: config.rules)
        var moves: [PlannedMove] = []
        var skipped: [SkippedFile] = []
        func canonical(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let destinationFolders = Set(config.rules.map { canonical(PathUtil.expand($0.destination)) })

        for url in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if v.isRegularFile != true {
                let ext = url.pathExtension.lowercased()
                let reason: SkippedFile.Reason
                if v.isSymbolicLink == true { reason = .alias }
                else if v.isDirectory != true { continue }   // 设备文件、套接字等：不列出
                else if !ext.isEmpty, ignored.contains(ext) { reason = .inProgress }   // Safari 的 .download 包
                else if v.isPackage == true { reason = .package }
                else if destinationFolders.contains(canonical(url)) { reason = .destinationFolder }
                else { reason = .folder }
                skipped.append(.init(source: url, reason: reason, ruleName: nil)); continue
            }
            if ignored.contains(url.pathExtension.lowercased()) {
                skipped.append(.init(source: url, reason: .inProgress, ruleName: nil)); continue
            }
            if let m = v.contentModificationDate, m > cutoff {
                skipped.append(.init(source: url, reason: .tooNew, ruleName: nil)); continue
            }

            let reader = sourceURLReader
            var facts = FileFacts(name: url.lastPathComponent, size: Int64(v.fileSize ?? 0),
                                  sourceURLs: { reader(url) })
            guard let rule = matcher.match(&facts) else {
                skipped.append(.init(source: url, reason: .noMatch, ruleName: nil)); continue
            }

            switch PathUtil.state(of: rule.destination, fileManager: fileManager) {
            case .invalid, .notADirectory:
                skipped.append(.init(source: url, reason: .destinationInvalid, ruleName: rule.name)); continue
            case .missing where !config.settings.autoCreateMissingDirectories:
                skipped.append(.init(source: url, reason: .destinationMissing, ruleName: rule.name)); continue
            default: break
            }
            let dest = PathUtil.expand(rule.destination)
            if dest.path == source.path {
                skipped.append(.init(source: url, reason: .alreadyInDestination, ruleName: rule.name)); continue
            }
            moves.append(.init(source: url, destinationDirectory: dest, ruleID: rule.id, ruleName: rule.name))
        }
        return SortPlan(sourceDirectory: source, moves: moves, skipped: skipped)
    }

    /// 执行计划。执行时重新检查源文件和重名，计划过期也不会覆盖文件。
    public func execute(_ plan: SortPlan, trigger: LogEntry.Trigger, now: () -> Date = Date.init) -> RunResult {
        let runID = UUID()
        var entries: [LogEntry] = []
        var moved = 0, failed = 0
        var createdDirs = Set<String>()

        for move in plan.moves {
            let name = move.source.lastPathComponent
            func fail(_ msg: String) {
                failed += 1
                entries.append(LogEntry(date: now(), kind: .failed, trigger: trigger, runID: runID, fileName: name,
                                        sourcePath: move.source.path, destinationPath: move.destinationDirectory.path,
                                        ruleName: move.ruleName, message: msg))
            }
            guard fileManager.fileExists(atPath: move.source.path) else { fail("源文件已不存在"); continue }

            var isDir: ObjCBool = false
            if !fileManager.fileExists(atPath: move.destinationDirectory.path, isDirectory: &isDir) {
                do {
                    try fileManager.createDirectory(at: move.destinationDirectory, withIntermediateDirectories: true)
                    if createdDirs.insert(move.destinationDirectory.path).inserted {
                        entries.append(LogEntry(date: now(), kind: .createdDirectory, trigger: trigger, runID: runID,
                                                destinationPath: move.destinationDirectory.path, ruleName: move.ruleName,
                                                message: "整理时自动创建"))
                    }
                } catch { fail("无法创建目标目录：\(error.localizedDescription)"); continue }
            } else if !isDir.boolValue {
                fail("目标路径不是目录"); continue
            }

            let dest = Self.uniqueDestination(move.destinationDirectory.appendingPathComponent(name), fileManager: fileManager)
            do {
                try fileManager.moveItem(at: move.source, to: dest)
                moved += 1
                entries.append(LogEntry(date: now(), kind: .moved, trigger: trigger, runID: runID, fileName: name,
                                        sourcePath: move.source.path, destinationPath: dest.path, ruleName: move.ruleName,
                                        message: dest.lastPathComponent == name ? nil : "重名，已改名为 \(dest.lastPathComponent)"))
            } catch {
                fail(error.localizedDescription)
            }
        }

        let missing = plan.skipped.filter { $0.reason == .destinationMissing || $0.reason == .destinationInvalid }
        var parts = ["移动 \(moved) 个"]
        if failed > 0 { parts.append("失败 \(failed) 个") }
        if !missing.isEmpty {
            let byRule = Dictionary(grouping: missing, by: { $0.ruleName ?? "?" })
                .map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: "、")
            parts.append("因目标目录不可用跳过 \(missing.count) 个（\(byRule)）")
        }
        let summary = parts.joined(separator: "，")
        entries.append(LogEntry(date: now(), kind: .runSummary, trigger: trigger, runID: runID,
                                sourcePath: plan.sourceDirectory.path, message: summary))
        return RunResult(runID: runID, entries: entries, movedCount: moved, failedCount: failed,
                         skippedMissingCount: missing.count, summary: summary)
    }

    /// 为所有启用规则创建缺失的目标目录。
    public func createMissingDirectories(for rules: [SortRule]) -> [LogEntry] {
        var entries: [LogEntry] = []
        var done = Set<String>()
        for rule in rules where rule.isEnabled && PathUtil.state(of: rule.destination, fileManager: fileManager) == .missing {
            let url = PathUtil.expand(rule.destination)
            guard done.insert(url.path).inserted else { continue }
            do {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
                entries.append(LogEntry(kind: .createdDirectory, trigger: .user, destinationPath: url.path,
                                        ruleName: rule.name, message: "一键创建"))
            } catch {
                entries.append(LogEntry(kind: .failed, trigger: .user, destinationPath: url.path, ruleName: rule.name,
                                        message: "创建目录失败：\(error.localizedDescription)"))
            }
        }
        return entries
    }

    /// 撤销一次移动：把文件放回原位置。原位置被占用时不覆盖。
    public func undo(_ entry: LogEntry) -> LogEntry {
        func result(_ kind: LogEntry.Kind, _ msg: String?) -> LogEntry {
            LogEntry(kind: kind, trigger: .user, fileName: entry.fileName, sourcePath: entry.destinationPath,
                     destinationPath: entry.sourcePath, ruleName: entry.ruleName, message: msg, relatedID: entry.id)
        }
        guard entry.kind == .moved, let from = entry.destinationPath, let to = entry.sourcePath else {
            return result(.failed, "这条记录不能撤销")
        }
        guard fileManager.fileExists(atPath: from) else { return result(.failed, "撤销失败：文件已不在 \(from)") }
        guard !fileManager.fileExists(atPath: to) else { return result(.failed, "撤销失败：原位置已有同名文件") }
        do {
            try fileManager.createDirectory(at: URL(fileURLWithPath: to).deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
            try fileManager.moveItem(atPath: from, toPath: to)
            return result(.undone, nil)
        } catch {
            return result(.failed, "撤销失败：\(error.localizedDescription)")
        }
    }

    /// 目标已存在时追加 " (1)"、" (2)"……；多段后缀保持在末尾 (a (1).tar.gz)
    public static func uniqueDestination(_ dest: URL, fileManager fm: FileManager) -> URL {
        guard fm.fileExists(atPath: dest.path) else { return dest }
        let name = dest.lastPathComponent
        let parent = dest.deletingLastPathComponent()
        var base = name, ext = ""
        let lower = name.lowercased()
        if let c = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst"].first(where: { lower.hasSuffix($0) && lower.count > $0.count }) {
            base = String(name.dropLast(c.count)); ext = String(name.suffix(c.count))
        } else if !dest.pathExtension.isEmpty {
            base = dest.deletingPathExtension().lastPathComponent; ext = "." + dest.pathExtension
        }
        var i = 1
        while true {
            let candidate = parent.appendingPathComponent("\(base) (\(i))\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            i += 1
        }
    }
}

// MARK: - 配置校验

public struct ConfigIssue: Identifiable, Hashable, Sendable {
    public enum Severity: Sendable { case warning, error }
    public let id = UUID()
    public let ruleID: UUID?
    public let severity: Severity
    public let message: String
}

public enum ConfigValidator {
    public static func issues(for config: AppConfig, fileManager fm: FileManager = .default) -> [ConfigIssue] {
        var out: [ConfigIssue] = []
        let enabled = config.rules.filter(\.isEnabled)

        if let idx = enabled.firstIndex(where: \.isCatchAll), idx < enabled.count - 1 {
            let shadowed = enabled[(idx + 1)...].map(\.name).joined(separator: "、")
            out.append(.init(ruleID: enabled[idx].id, severity: .warning,
                             message: "「\(enabled[idx].name)」匹配所有文件，排在它后面的规则不会生效：\(shadowed)"))
        }

        // 同一后缀出现在多条“纯后缀”规则里：后面那条永远轮不到
        var owner: [String: String] = [:]
        for rule in enabled where rule.conditions.isEmpty {
            for ext in rule.extensions {
                if let first = owner[ext] {
                    out.append(.init(ruleID: rule.id, severity: .warning,
                                     message: "「\(rule.name)」的后缀 .\(ext) 已被前面的「\(first)」匹配，不会生效"))
                } else { owner[ext] = rule.name }
            }
        }

        for rule in config.rules {
            if rule.name.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(.init(ruleID: rule.id, severity: .error, message: "有一条规则没有名称"))
            }
            if rule.isEnabled, PathUtil.state(of: rule.destination, fileManager: fm) == .invalid {
                out.append(.init(ruleID: rule.id, severity: .error, message: "「\(rule.name)」的目标目录不是有效的绝对路径"))
            }
            for c in rule.conditions {
                if c.kind == .nameRegex, !RuleMatcher.isValidRegex(c.value) {
                    out.append(.init(ruleID: rule.id, severity: .error, message: "「\(rule.name)」的正则表达式无效：\(c.value)"))
                }
                if c.kind.isNumeric, Double(c.value) == nil {
                    out.append(.init(ruleID: rule.id, severity: .error, message: "「\(rule.name)」的大小条件需要填数字"))
                }
            }
        }
        return out
    }
}
