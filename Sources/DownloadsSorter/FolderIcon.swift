import AppKit
import SwiftUI
import SorterCore

/// 生成 Finder 文件夹图标：以系统文件夹图标为底，染成规则颜色，
/// 再在文件夹正面压上规则的 SF Symbol（和 Finder 自带“带符号的文件夹”同一种外观）。
enum FolderIcon {
    private static let pixels = 1024

    static func image(symbol: String, color: String) -> NSImage {
        let size = NSSize(width: 512, height: 512)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return NSWorkspace.shared.icon(for: .folder) }
        rep.size = size

        let tint = NSColor(RuleColor.color(color)).usingColorSpace(.sRGB) ?? .systemBlue
        let rect = NSRect(origin: .zero, size: size)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high

        // 1. 系统文件夹图标
        let folder = NSWorkspace.shared.icon(for: .folder)
        folder.draw(in: rect)
        // 2. 染色：保留文件夹原有的明暗层次，只换色相和饱和度；只作用在文件夹不透明的部分
        tint.set()
        rect.fill(using: .color)
        folder.draw(in: rect, from: .zero, operation: .destinationIn, fraction: 1)

        // 3. 文件夹正面的符号，用同色系更深的颜色，像压印上去一样
        if let symbolImage = symbolImage(symbol, color: tint.shadow(withLevel: 0.35) ?? tint) {
            let body = NSRect(x: size.width * 0.08, y: size.height * 0.16,
                              width: size.width * 0.84, height: size.height * 0.56)
            let maxSide = body.height * 0.6
            let s = symbolImage.size
            let scale = min(maxSide / s.width, maxSide / s.height)
            let target = NSRect(x: body.midX - s.width * scale / 2, y: body.midY - s.height * scale / 2,
                                width: s.width * scale, height: s.height * scale)
            symbolImage.draw(in: target, from: .zero, operation: .sourceOver, fraction: 0.85)
        }

        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private static func symbolImage(_ name: String, color: NSColor) -> NSImage? {
        let symbol = isValidSymbol(name) ? name : "questionmark"
        let config = NSImage.SymbolConfiguration(pointSize: 200, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    /// 给已存在的目录设置图标；返回是否成功
    @discardableResult
    static func apply(to rule: SortRule) -> Bool {
        let url = PathUtil.expand(rule.destination)
        guard PathUtil.state(of: rule.destination) == .exists else { return false }
        return NSWorkspace.shared.setIcon(image(symbol: rule.icon, color: rule.color), forFile: url.path, options: [])
    }

    /// 去掉自定义图标，恢复系统默认文件夹外观
    @discardableResult
    static func remove(from rule: SortRule) -> Bool {
        let url = PathUtil.expand(rule.destination)
        guard PathUtil.state(of: rule.destination) == .exists else { return false }
        return NSWorkspace.shared.setIcon(nil, forFile: url.path, options: [])
    }
}

/// 编辑器里预览 Finder 中的样子
struct FolderIconPreview: View {
    let symbol: String
    let color: String
    var size: CGFloat = 64

    var body: some View {
        Image(nsImage: FolderIcon.image(symbol: symbol, color: color))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}
