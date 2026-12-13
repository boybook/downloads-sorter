import Foundation

/// 一条操作日志。每次移动、失败、创建目录、撤销和每轮整理的汇总都会记一条。
public struct LogEntry: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case moved, failed, createdDirectory, undone, runSummary

        public var title: String {
            switch self {
            case .moved: "移动"
            case .failed: "失败"
            case .createdDirectory: "创建目录"
            case .undone: "撤销"
            case .runSummary: "整理汇总"
            }
        }
    }

    public enum Trigger: String, Codable, Sendable {
        case manual, scheduled, user
        public var title: String {
            switch self {
            case .manual: "手动整理"
            case .scheduled: "定时整理"
            case .user: "用户操作"
            }
        }
    }

    public var id: UUID
    public var date: Date
    public var kind: Kind
    public var trigger: Trigger
    public var runID: UUID?
    public var fileName: String?
    public var sourcePath: String?
    public var destinationPath: String?
    public var ruleName: String?
    public var message: String?
    public var relatedID: UUID?   // 撤销记录指向被撤销的移动记录

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, trigger: Trigger, runID: UUID? = nil,
                fileName: String? = nil, sourcePath: String? = nil, destinationPath: String? = nil,
                ruleName: String? = nil, message: String? = nil, relatedID: UUID? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.trigger = trigger
        self.runID = runID
        self.fileName = fileName
        self.sourcePath = sourcePath
        self.destinationPath = destinationPath
        self.ruleName = ruleName
        self.message = message
        self.relatedID = relatedID
    }
}

/// JSON Lines 日志文件：一行一条，只追加。超过大小上限时归档成带时间戳的文件。
public final class LogStore {
    public let fileURL: URL
    public let maxBytes: Int
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(fileURL: URL, maxBytes: Int = 5 * 1_048_576) {
        self.fileURL = fileURL
        self.maxBytes = maxBytes
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var c = enc.singleValueContainer()
            try c.encode(LogStore.makeDateFormatter().string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            if let d = LogStore.makeDateFormatter().date(from: s) ?? ISO8601DateFormatter().date(from: s) { return d }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "bad date \(s)"))
        }
    }

    public func append(_ entries: [LogEntry]) throws {
        guard !entries.isEmpty else { return }
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try rotateIfNeeded()
        var data = Data()
        for e in entries {
            data.append(try encoder.encode(e))
            data.append(0x0A)
        }
        if !fm.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL)
            return
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    /// 读取当前日志文件（不含已归档的），旧的在前。坏行跳过。
    public func loadAll() -> [LogEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(LogEntry.self, from: Data($0)) }
    }

    /// 清空当前日志（归档文件保留）
    public func clear() throws {
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.removeItem(at: fileURL)
        }
    }

    /// 带毫秒的 ISO 8601，保证读回来的时间与写入一致
    static func makeDateFormatter() -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }

    private func rotateIfNeeded() throws {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int, size >= maxBytes else { return }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let base = fileURL.deletingPathExtension().lastPathComponent
        let archived = SorterEngine.uniqueDestination(
            fileURL.deletingLastPathComponent()
                .appendingPathComponent("\(base)-\(f.string(from: Date())).\(fileURL.pathExtension)"),
            fileManager: fm)
        try fm.moveItem(at: fileURL, to: archived)
    }
}

/// 配置文件读写
public struct ConfigStore {
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DownloadsSorter", isDirectory: true)
    }

    /// 文件不存在返回默认配置；文件损坏时备份后返回默认配置，避免覆盖用户数据。
    public func load() -> AppConfig {
        guard let data = try? Data(contentsOf: fileURL) else { return .makeDefault() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let s = try? container.decode(String.self) {
                if let d = LogStore.makeDateFormatter().date(from: s) ?? ISO8601DateFormatter().date(from: s) {
                    return d
                }
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "bad date \(s)")
            }
            return Date(timeIntervalSinceReferenceDate: try container.decode(Double.self))
        }
        if let cfg = try? dec.decode(AppConfig.self, from: data) { return cfg }
        let backup = fileURL.deletingPathExtension().appendingPathExtension("broken-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.copyItem(at: fileURL, to: backup)
        return .makeDefault()
    }

    public func save(_ config: AppConfig) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(LogStore.makeDateFormatter().string(from: date))
        }
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(config).write(to: fileURL, options: .atomic)
    }
}
