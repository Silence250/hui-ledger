#if DEBUG && os(iOS)
import SwiftUI
import UIKit

/// 仅调试版：`-longShot <名字>` 把当前页面**整页**存成长图（自动向下滚动、逐屏拼接），
/// 存到 App 容器的 tmp 目录，然后退出。
///
/// 为什么这么做：模拟器 `simctl io screenshot` 只能截到一屏；上架素材要能看到页面下半部分，
/// 所以这里直接让滚动视图滚到底，把每一屏拼成一张完整长图。
///
/// 参数：`-longShotDelay <秒>` 改首次抓图的等待时间（默认 2.5）
enum LongShot {
    /// 最多拼多少屏（防止某个页面特别长时吃光内存）
    static let maxScreens = 14

    @MainActor static func runIfRequested() {
        guard let name = UserDefaults.standard.string(forKey: "longShot") else { return }
        let delay = max(2.5, UserDefaults.standard.double(forKey: "longShotDelay"))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
            capture(to: url) {
                print("LONGSHOT \(name) \(sizeText(url))")
                exit(0)
            }
        }
    }

    static func sizeText(_ url: URL) -> String {
        guard let img = UIImage(contentsOfFile: url.path) else { return "saved=NO" }
        return "saved=\(Int(img.size.width * img.scale))x\(Int(img.size.height * img.scale))"
    }

    // MARK: - 找窗口和主滚动视图

    @MainActor private static func keyWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return windows.first { $0.isKeyWindow } ?? windows.first
    }

    private static func scrollViews(in view: UIView, out: inout [UIScrollView]) {
        if let s = view as? UIScrollView { out.append(s) }
        for sub in view.subviews { scrollViews(in: sub, out: &out) }
    }

    /// 页面主滚动视图。
    /// 先按「窗口中心点命中的那个视图往上找最近的 UIScrollView」——这样弹出 sheet（设置页）时
    /// 拿到的是 sheet 里的列表，而不是底下的概览页；找不到再退回「面积最大的可滚动视图」。
    @MainActor private static func mainScrollView(in window: UIWindow) -> UIScrollView? {
        var all: [UIScrollView] = []
        scrollViews(in: window, out: &all)
        func canScroll(_ s: UIScrollView) -> Bool {
            guard s.window != nil, !s.isHidden, s.alpha > 0.01 else { return false }
            let ins = s.adjustedContentInset
            let visible = s.bounds.height - ins.top - ins.bottom
            return s.contentSize.height > max(0, visible) + 8
        }
        // 1) 中心点命中 → 往上找最近的滚动视图
        let center = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        var v: UIView? = window.hitTest(center, with: nil)
        while let cur = v {
            if let s = cur as? UIScrollView, canScroll(s) { return s }
            v = cur.superview
        }
        // 2) 退路：面积最大的可滚动视图
        return all.filter(canScroll).max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    // MARK: - 逐屏抓 + 拼接

    @MainActor static func capture(to url: URL, done: @escaping () -> Void) {
        guard let window = keyWindow(), let scroll = mainScrollView(in: window) else {
            print("LONGSHOT 没找到可滚动的视图")
            done()
            return
        }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = window.screen.scale
        fmt.opaque = true

        // 内容真正可见的窗口区域（去掉导航栏 inset、底部 tab 栏 inset）
        let frame = scroll.convert(scroll.bounds, to: window)
        var ins = scroll.adjustedContentInset
        let visibleTop = frame.minY + ins.top
        let visibleH = max(1, frame.height - ins.top - ins.bottom)
        let step = floor(visibleH * 0.8)            // 重叠 20%，接缝处不丢行

        var shots: [(offset: CGFloat, image: UIImage)] = []
        var offset: CGFloat = 0
        var contentH = scroll.contentSize.height
        var maxOffset = max(0, contentH - visibleH)

        print("LONGSHOT 窗口 \(Int(window.bounds.width))x\(Int(window.bounds.height)) 可见高 \(Int(visibleH)) 内容高 \(Int(contentH))")

        // List 是懒加载，越往下滚内容可能越长，所以边抓边看最新的 contentSize
        func next() {
            scroll.setContentOffset(CGPoint(x: 0, y: -ins.top + offset), animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                let image = UIGraphicsImageRenderer(size: window.bounds.size, format: fmt).image { _ in
                    window.drawHierarchy(in: CGRect(origin: .zero, size: window.bounds.size), afterScreenUpdates: true)
                }
                shots.append((offset, image))
                // 重新读一次（可能在滚动中变长/底栏 inset 变化）
                ins = scroll.adjustedContentInset
                contentH = max(contentH, scroll.contentSize.height)
                maxOffset = max(0, contentH - (frame.height - ins.top - ins.bottom))
                if offset < maxOffset - 1, shots.count < maxScreens {
                    offset = min(offset + step, maxOffset)
                    next()
                    return
                }
                // 全部抓完，拼成一张
                let totalH = visibleTop + contentH
                let renderer = UIGraphicsImageRenderer(size: CGSize(width: window.bounds.width, height: totalH), format: fmt)
                let out = renderer.image { _ in
                    // 顶部固定区域（标题栏、分段控件）取第一屏
                    if let first = shots.first {
                        crop(first.image, CGRect(x: 0, y: 0, width: frame.width, height: visibleTop), scale: fmt.scale)
                            .draw(at: .zero)
                    }
                    let src = CGRect(x: 0, y: visibleTop, width: frame.width, height: visibleH)
                    for s in shots {
                        crop(s.image, src, scale: fmt.scale).draw(at: CGPoint(x: 0, y: visibleTop + s.offset))
                    }
                }
                if let png = out.pngData() { try? png.write(to: url) }
                print("LONGSHOT 屏数 \(shots.count) 内容高 \(Int(contentH))")
                done()
            }
        }
        next()
    }

    private static func crop(_ image: UIImage, _ rect: CGRect, scale: CGFloat) -> UIImage {
        let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
        guard let cg = image.cgImage?.cropping(to: px) else { return image }
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }
}
#endif
