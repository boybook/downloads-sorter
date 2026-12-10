import Foundation
import CoreServices

/// 被匹配文件的信息。来源网址读取有开销，只在规则用到时才取。
public struct FileFacts {
    public let name: String
    public let size: Int64
    private let sourceURLsProvider: () -> [String]
    private var cachedSourceURLs: [String]?

    public init(name: String, size: Int64, sourceURLs: @escaping () -> [String] = { [] }) {
        self.name = name
        self.size = size
        self.sourceURLsProvider = sourceURLs
    }

    public mutating func sourceURLs() -> [String] {
        if let c = cachedSourceURLs { return c }
        let v = sourceURLsProvider()
        cachedSourceURLs = v
        return v
    }

    /// 读取 Finder “来源”元数据 (kMDItemWhereFroms)
    public static func whereFroms(of url: URL) -> [String] {
        guard let item = MDItemCreate(nil, url.path as CFString),
              let value = MDItemCopyAttribute(item, kMDItemWhereFroms) as? [String] else { return [] }
        return value
    }
}

/// 规则匹配：按顺序检查，第一条命中的启用规则生效。
public struct RuleMatcher {
    private let rules: [SortRule]
    private var regexCache: [String: NSRegularExpression?] = [:]

    public init(rules: [SortRule]) {
        self.rules = rules.filter(\.isEnabled)
    }

    public mutating func match(_ facts: inout FileFacts) -> SortRule? {
        for rule in rules where matches(rule, &facts) { return rule }
        return nil
    }

    public mutating func matches(_ rule: SortRule, _ facts: inout FileFacts) -> Bool {
        let lower = facts.name.lowercased()
        if !rule.extensions.isEmpty {
            // 支持多段后缀 (tar.gz)；要求后缀前还有文件名
            let hit = rule.extensions.contains { ext in
                lower.hasSuffix("." + ext) && lower.count > ext.count + 1
            }
            if !hit { return false }
        }
        if rule.conditions.isEmpty { return true }
        switch rule.logic {
        case .all: return rule.conditions.allSatisfy { evaluate($0, &facts) }
        case .any: return rule.conditions.contains { evaluate($0, &facts) }
        }
    }

    private mutating func evaluate(_ c: MatchCondition, _ facts: inout FileFacts) -> Bool {
        let value = c.value.trimmingCharacters(in: .whitespaces)
        switch c.kind {
        case .nameContains:
            return !value.isEmpty && facts.name.localizedCaseInsensitiveContains(value)
        case .nameNotContains:
            return value.isEmpty || !facts.name.localizedCaseInsensitiveContains(value)
        case .nameRegex:
            guard let re = regex(value) else { return false }
            let range = NSRange(facts.name.startIndex..., in: facts.name)
            return re.firstMatch(in: facts.name, range: range) != nil
        case .sizeGreaterMB:
            guard let mb = Double(value) else { return false }
            return Double(facts.size) > mb * 1_048_576
        case .sizeLessMB:
            guard let mb = Double(value) else { return false }
            return Double(facts.size) < mb * 1_048_576
        case .sourceURLContains:
            guard !value.isEmpty else { return false }
            return facts.sourceURLs().contains { $0.localizedCaseInsensitiveContains(value) }
        }
    }

    private mutating func regex(_ pattern: String) -> NSRegularExpression? {
        if let cached = regexCache[pattern] { return cached }
        let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        regexCache[pattern] = re
        return re
    }

    /// 供 UI 校验
    public static func isValidRegex(_ pattern: String) -> Bool {
        (try? NSRegularExpression(pattern: pattern)) != nil
    }
}
