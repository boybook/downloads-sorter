import SwiftUI
import AppKit
import SorterCore

// MARK: - 颜色：兼容预设名称（默认规则）和 #RRGGBB（ColorPicker 选出的）

enum RuleColor {
    private static let named: [String: Color] = [
        "blue": .blue, "purple": .purple, "pink": .pink, "red": .red, "orange": .orange,
        "yellow": .yellow, "green": .green, "teal": .teal, "brown": .brown, "gray": .gray,
    ]

    static func color(_ raw: String) -> Color {
        if let c = named[raw] { return c }
        let hex = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return .accentColor }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    static func hex(_ color: Color) -> String {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return "blue" }
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}

let presetIcons = [
    "folder", "tray.full", "archivebox", "shippingbox", "doc.zipper", "doc.text", "doc.richtext", "book",
    "photo", "camera", "paintpalette", "film", "play.rectangle", "music.note", "waveform", "mic",
    "chevron.left.forwardslash.chevron.right", "terminal", "cpu", "externaldrive", "gamecontroller", "cube",
    "tablecells", "chart.bar", "envelope", "paperclip", "link", "globe", "cart", "creditcard",
    "star", "heart", "flag", "tag", "bookmark", "clock", "calendar", "person", "briefcase",
    "graduationcap", "hammer", "wrench.and.screwdriver", "trash", "questionmark.folder", "sparkles",
]

func isValidSymbol(_ name: String) -> Bool { NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil }

/// 规则图标：彩色圆角底的 SF Symbol
struct RuleIcon: View {
    let icon: String
    let color: String
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: isValidSymbol(icon) ? icon : "questionmark.square.dashed")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RuleColor.color(color).gradient, in: .rect(cornerRadius: size * 0.27, style: .continuous))
    }
}

// MARK: - 后缀列表 <-> 文本 ("png, jpg, tar.gz")

struct ExtensionListFormat: ParseableFormatStyle {
    var parseStrategy: Strategy { Strategy() }

    func format(_ value: [String]) -> String { value.joined(separator: ", ") }

    struct Strategy: ParseStrategy {
        func parse(_ value: String) throws -> [String] {
            var out: [String] = []
            for part in value.split(whereSeparator: { ",，; ".contains($0) }) {
                let ext = SortRule.normalizeExtension(String(part))
                if !ext.isEmpty, !out.contains(ext) { out.append(ext) }
            }
            return out
        }
    }
}

extension FormatStyle where Self == ExtensionListFormat {
    static var extensionList: ExtensionListFormat { ExtensionListFormat() }
}

// MARK: - 目录字段：在 Form 里产生“路径”和“状态”两行

struct PathField: View {
    @Environment(AppModel.self) private var model
    let title: String
    @Binding var path: String
    @State private var picking = false

    var body: some View {
        LabeledContent(title) {
            HStack {
                TextField(title, text: $path, prompt: Text("~/Downloads/…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                Button("选择…") { picking = true }
                Button("打开", systemImage: "arrow.up.forward.app") { model.openFolder(path) }
                    .labelStyle(.iconOnly)
                    .help("在 Finder 中打开")
                    .disabled(model.directoryState(path) != .exists)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            if case let .success(url) = result { path = PathUtil.abbreviate(url) }
        }
        .fileDialogDefaultDirectory(defaultDirectory)

        DirectoryStatusLabel(path: path)
    }

    private var defaultDirectory: URL {
        let url = PathUtil.expand(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
    }
}

struct DirectoryStatusLabel: View {
    @Environment(AppModel.self) private var model
    let path: String

    var body: some View {
        switch model.directoryState(path) {
        case .exists:
            Label("目录已存在", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .missing:
            Label("目录不存在，点工具栏的“创建目录”即可创建", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .notADirectory:
            Label("这个路径是文件，不是目录", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        case .invalid:
            Label("请填写以 / 或 ~ 开头的绝对路径", systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }
}
