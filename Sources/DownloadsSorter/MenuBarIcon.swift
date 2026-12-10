import AppKit

/// 菜单栏图标：三张高低错落的卡片立在收纳盒里，像桌面文件分类架，表达“分类归档”。
/// 画成模板图（单色 + 透明），由系统按菜单栏的浅色 / 深色外观着色；
/// 卡片和收纳盒之间用透明细缝分开，16pt 下也能分辨层次。
enum MenuBarIcon {
    static let image: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current else { return false }
            let gap: CGFloat = 1.1   // 形状之间的透明缝

            /// 先用透明描边挖出一圈缝，再填充形状，叠在后面形状上时边界清晰
            func draw(_ path: NSBezierPath) {
                ctx.compositingOperation = .clear
                path.lineWidth = gap * 2
                path.stroke()
                ctx.compositingOperation = .sourceOver
                NSColor.black.setFill()
                path.fill()
            }

            /// 一张卡片：底边中心 (cx, 5)，宽 4.6、高 h，绕底边中心向右倾斜 10°
            func card(cx: CGFloat, h: CGFloat) -> NSBezierPath {
                let p = NSBezierPath(roundedRect: NSRect(x: -2.3, y: 0, width: 4.6, height: h),
                                     xRadius: 1.1, yRadius: 1.1)
                var t = AffineTransform(translationByX: cx, byY: 5)
                t.rotate(byDegrees: -10)
                p.transform(using: t)
                return p
            }

            // 像桌面文件分类架：从左到右高度递减，形成台阶，后面的先画
            draw(card(cx: 5.2, h: 11.5))
            draw(card(cx: 8.9, h: 9.5))
            draw(card(cx: 12.6, h: 7.5))
            // 收纳盒：下方圆角更大，和 App 图标一致
            let tray = NSBezierPath()
            let r = NSRect(x: 2, y: 1.5, width: 14, height: 7)
            tray.move(to: NSPoint(x: r.minX, y: r.maxY - 1))
            tray.appendArc(withCenter: NSPoint(x: r.minX + 1, y: r.maxY - 1), radius: 1, startAngle: 180, endAngle: 90, clockwise: true)
            tray.line(to: NSPoint(x: r.maxX - 1, y: r.maxY))
            tray.appendArc(withCenter: NSPoint(x: r.maxX - 1, y: r.maxY - 1), radius: 1, startAngle: 90, endAngle: 0, clockwise: true)
            tray.line(to: NSPoint(x: r.maxX, y: r.minY + 2.6))
            tray.appendArc(withCenter: NSPoint(x: r.maxX - 2.6, y: r.minY + 2.6), radius: 2.6, startAngle: 0, endAngle: 270, clockwise: true)
            tray.line(to: NSPoint(x: r.minX + 2.6, y: r.minY))
            tray.appendArc(withCenter: NSPoint(x: r.minX + 2.6, y: r.minY + 2.6), radius: 2.6, startAngle: 270, endAngle: 180, clockwise: true)
            tray.close()
            draw(tray)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "下载整理"
        return image
    }()
}
