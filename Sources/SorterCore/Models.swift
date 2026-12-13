import Foundation

// MARK: - 匹配条件

public struct MatchCondition: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case nameContains      // 文件名包含
        case nameNotContains   // 文件名不包含
        case nameRegex         // 文件名匹配正则
        case sizeGreaterMB     // 大小大于 (MB)
        case sizeLessMB        // 大小小于 (MB)
        case sourceURLContains // 下载来源网址包含（来自 Finder“来源”信息）

        public var title: String {
            switch self {
            case .nameContains: "文件名包含"
            case .nameNotContains: "文件名不包含"
            case .nameRegex: "文件名匹配正则"
            case .sizeGreaterMB: "大小大于 (MB)"
            case .sizeLessMB: "大小小于 (MB)"
            case .sourceURLContains: "来源网址包含"
            }
        }

        public var isNumeric: Bool { self == .sizeGreaterMB || self == .sizeLessMB }
    }

    public var id: UUID
    public var kind: Kind
    public var value: String

    public init(id: UUID = UUID(), kind: Kind, value: String) {
        self.id = id
        self.kind = kind
        self.value = value
    }
}

// MARK: - 规则

public struct SortRule: Codable, Identifiable, Hashable, Sendable {
    public enum Logic: String, Codable, CaseIterable, Sendable {
        case all, any
        public var title: String { self == .all ? "满足全部条件" : "满足任一条件" }
    }

    public var id: UUID
    public var name: String
    public var icon: String          // SF Symbol 名称
    public var color: String         // RuleColor.rawValue
    public var isEnabled: Bool
    public var extensions: [String]  // 小写、不含点；空 = 不限后缀
    public var conditions: [MatchCondition]
    public var logic: Logic
    public var destination: String   // 可含 ~

    public init(id: UUID = UUID(), name: String, icon: String = "folder", color: String = "blue",
                isEnabled: Bool = true, extensions: [String] = [], conditions: [MatchCondition] = [],
                logic: Logic = .all, destination: String) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.isEnabled = isEnabled
        self.extensions = extensions.map(Self.normalizeExtension).filter { !$0.isEmpty }
        self.conditions = conditions
        self.logic = logic
        self.destination = destination
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "未命名规则"
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "folder"
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "blue"
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        extensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? []
        conditions = try c.decodeIfPresent([MatchCondition].self, forKey: .conditions) ?? []
        logic = try c.decodeIfPresent(Logic.self, forKey: .logic) ?? .all
        destination = try c.decodeIfPresent(String.self, forKey: .destination) ?? ""
    }

    /// 没有后缀限制也没有条件：匹配一切文件（兜底规则）
    public var isCatchAll: Bool { extensions.isEmpty && conditions.isEmpty }

    /// "*.PNG" / ".png" / " png " -> "png"
    public static func normalizeExtension(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("*") { s.removeFirst() }
        while s.hasPrefix(".") { s.removeFirst() }
        return s
    }
}

// MARK: - 全局设置

public struct SorterSettings: Codable, Equatable, Sendable {
    public var sourcePath: String = "~/Downloads"
    public var autoRunEnabled: Bool = false
    public var intervalMinutes: Int = 60
    /// 下次定时整理的触发时间（持久化后重启不会丢失手动指定的时间点）
    public var nextRunDate: Date? = nil
    public var minAgeMinutes: Int = 5
    public var autoCreateMissingDirectories: Bool = false
    /// 创建目标目录时，把规则的图标和颜色应用为 Finder 文件夹图标
    public var applyFolderIcons: Bool = true
    /// 下载中的临时文件：Chrome/Edge、Firefox、Safari、Opera、迅雷、aria2、qBittorrent、µTorrent、BitComet、
    /// Free Download Manager 等，以及常见的临时文件
    public var ignoredExtensions: [String] = ["crdownload", "part", "download", "partial", "opdownload",
                                              "xltd", "td", "aria2", "!qb", "!ut", "bc!", "fdmdownload", "dtapart",
                                              "tmp", "temp"]

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = SorterSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sourcePath = try c.decodeIfPresent(String.self, forKey: .sourcePath) ?? d.sourcePath
        autoRunEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoRunEnabled) ?? d.autoRunEnabled
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? d.intervalMinutes
        nextRunDate = try c.decodeIfPresent(Date.self, forKey: .nextRunDate) ?? d.nextRunDate
        minAgeMinutes = try c.decodeIfPresent(Int.self, forKey: .minAgeMinutes) ?? d.minAgeMinutes
        autoCreateMissingDirectories = try c.decodeIfPresent(Bool.self, forKey: .autoCreateMissingDirectories) ?? d.autoCreateMissingDirectories
        ignoredExtensions = try c.decodeIfPresent([String].self, forKey: .ignoredExtensions) ?? d.ignoredExtensions
        applyFolderIcons = try c.decodeIfPresent(Bool.self, forKey: .applyFolderIcons) ?? d.applyFolderIcons
    }
}

// MARK: - 配置

public struct AppConfig: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var rules: [SortRule]
    public var settings: SorterSettings

    public init(rules: [SortRule], settings: SorterSettings = SorterSettings()) {
        self.rules = rules
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        rules = try c.decodeIfPresent([SortRule].self, forKey: .rules) ?? AppConfig.defaultRules()
        settings = try c.decodeIfPresent(SorterSettings.self, forKey: .settings) ?? SorterSettings()
    }

    /// 默认归档位置：整理后的文件移出“下载”，按规则名分到这里的子文件夹
    public static let defaultArchiveBase = "~/Documents/下载归档"

    public static func defaultRules(base: String = defaultArchiveBase) -> [SortRule] {
        func r(_ name: String, _ icon: String, _ color: String, _ exts: [String],
               nameRegex: String? = nil) -> SortRule {
            SortRule(name: name, icon: icon, color: color, extensions: exts,
                     conditions: nameRegex.map { [MatchCondition(kind: .nameRegex, value: $0)] } ?? [],
                     destination: "\(base)/\(name)")
        }
        // 规则按顺序匹配、第一条命中的生效：先放按文件名识别的规则，再放纯后缀规则，最后兜底
        return [
            // —— 按文件名识别 ——
            // macOS（截屏/屏幕快照/录屏/Screenshot/Screen Shot/Screen Recording）、CleanShot、Snipaste、微信/QQ 截图
            r("截图与录屏", "camera.viewfinder", "#5856D6",
              ["png", "jpg", "jpeg", "heic", "tiff", "gif", "webp", "mov", "mp4"],
              nameRegex: "^(截屏|截图|屏幕快照|录屏|屏幕录制|Screenshot|Screen Shot|Screen Recording|CleanShot|Snipaste|微信截图|QQ截图)"),
            // 电子发票（含 OFD 与全电发票 XML）、收据、账单、报销单据
            r("票据", "receipt", "green",
              ["pdf", "ofd", "xml", "jpg", "jpeg", "png", "heic"],
              nameRegex: "发票|收据|账单|对账单|报销|行程单|invoice|receipt"),

            // —— 按后缀 ——
            r("安装包", "shippingbox", "orange",
              ["dmg", "pkg", "mpkg", "xip", "iso", "img",
               "exe", "msi", "msix", "msixbundle", "appx", "appxbundle",
               "apk", "apks", "xapk", "ipa", "deb", "rpm", "appimage", "flatpak", "snap"]),
            r("压缩包", "doc.zipper", "brown",
              ["zip", "rar", "7z", "tar", "tar.gz", "tgz", "gz", "tar.bz2", "tbz", "tbz2", "bz2",
               "tar.xz", "txz", "xz", "tar.zst", "zst", "lz", "lz4", "lzma", "z", "cab", "arj", "sit", "sitx", "cpio"]),
            r("图片", "photo", "pink",
              ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "heic", "heif", "avif", "jxl",
               "bmp", "tif", "tiff", "svg", "ico", "icns", "tga", "exr", "hdr",
               // 相机 RAW
               "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2",
               "pef", "srw", "x3f", "3fr", "iiq", "erf", "raw"]),
            r("影音", "play.rectangle", "teal",
              [// 视频
               "mp4", "m4v", "mov", "mkv", "avi", "wmv", "flv", "f4v", "webm", "mpg", "mpeg", "m2v",
               "ts", "mts", "m2ts", "vob", "3gp", "3g2", "ogv", "rm", "rmvb", "asf", "divx",
               // 字幕跟视频放在一起
               "srt", "ass", "ssa", "vtt",
               // 音频
               "mp3", "m4a", "m4b", "m4r", "aac", "wav", "aif", "aiff", "aifc", "flac", "ogg", "oga",
               "opus", "wma", "ape", "wv", "mka", "mid", "midi", "amr", "caf", "dsf", "dff"]),
            // 文档、表格、演示（Office / iWork / WPS 三件套）与电子书
            r("文档", "doc.text", "blue",
              [// 文字
               "pdf", "doc", "docx", "docm", "dot", "dotx", "odt", "rtf", "txt", "md", "markdown",
               "pages", "tex", "wps", "ofd", "eml", "msg", "ics", "vcf",
               // 表格
               "xls", "xlsx", "xlsm", "xlsb", "xltx", "csv", "tsv", "numbers", "ods", "et",
               // 演示
               "ppt", "pptx", "pptm", "pps", "ppsx", "key", "odp", "dps",
               // 电子书
               "epub", "mobi", "azw", "azw3", "kfx", "fb2", "djvu", "cbz", "cbr", "cb7", "ibooks"]),
            r("设计素材", "paintpalette", "purple",
              [// 设计稿
               "psd", "psb", "ai", "eps", "sketch", "fig", "xd", "afdesign", "afphoto", "afpub",
               "indd", "idml", "cdr", "xcf", "kra", "procreate", "clip",
               // 3D 模型与打印
               "stl", "3mf", "obj", "fbx", "blend", "glb", "gltf", "usdz", "usd", "usda", "dae",
               "step", "stp", "iges", "igs", "f3d", "skp", "gcode",
               // 字体
               "ttf", "otf", "ttc", "otc", "woff", "woff2", "dfont", "pfb"]),
            r("代码", "terminal", "#3A3A3C",
              ["swift", "py", "ipynb", "js", "mjs", "cjs", "jsx", "tsx", "vue", "svelte",
               "java", "kt", "kts", "scala", "groovy", "gradle", "c", "h", "cc", "cpp", "cxx", "hpp", "hh", "m", "mm",
               "cs", "go", "rs", "rb", "php", "pl", "lua", "r", "dart", "zig", "hs", "ex", "exs", "erl", "clj",
               "sql", "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd",
               "json", "jsonc", "xml", "yaml", "yml", "toml", "ini", "plist", "html", "htm", "css", "scss", "sass", "less",
               "patch", "diff", "jar", "war", "whl"]),

            // —— 兜底 ——
            r("其他", "questionmark.folder", "gray", []),
        ]
    }

    public static func makeDefault() -> AppConfig { AppConfig(rules: defaultRules()) }
}

// MARK: - 路径工具

public enum PathUtil {
    public static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }

    public static func abbreviate(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    public enum DirectoryState: Sendable { case exists, missing, notADirectory, invalid }

    public static func state(of path: String, fileManager fm: FileManager = .default) -> DirectoryState {
        let trimmed = path.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, (trimmed.hasPrefix("/") || trimmed.hasPrefix("~")) else { return .invalid }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: expand(trimmed).path, isDirectory: &isDir) else { return .missing }
        return isDir.boolValue ? .exists : .notADirectory
    }
}
