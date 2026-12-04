#if DEBUG
import Foundation
import SwiftData

/// 仅调试版：启动参数 -seedDir <目录> 会导入该目录下的 mymoney.sqlite 和截图，方便在模拟器里验证完整流程。
enum DebugSeed {
    static var initialTab: Int { UserDefaults.standard.integer(forKey: "demoTab") }

    @MainActor static func runIfRequested(context: ModelContext) {
        guard let dir = UserDefaults.standard.string(forKey: "seedDir"),
              (try? context.fetchCount(FetchDescriptor<LedgerEntry>(predicate: #Predicate { $0.sourceKey != "" }))) == 0 else { return }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(atPath: dir)) ?? []

        var parsed: [ParsedExchange] = []
        for f in files where (f.hasSuffix(".png") || f.hasSuffix(".jpg")) && !UserDefaults.standard.bool(forKey: "seedNoShots") {
            if let d = fm.contents(atPath: dir + "/" + f), let lines = try? OCRService.recognizeLines(imageData: d) {
                parsed += RevolutParser.parse(lines: lines)
            }
        }
        for p in RevolutParser.merge(parsed) where p.isComplete {
            context.insert(Exchange(date: p.date!, cnyAmount: p.cny!, jpyAmount: p.jpy!, feeJPY: p.feeJPY,
                                    quotedRate: p.quotedRate ?? 0, note: "Revolut → 支付宝", source: "screenshot"))
        }
        if files.contains("mymoney.sqlite"), let r = try? MyMoneyImporter.load(from: URL(fileURLWithPath: dir + "/mymoney.sqlite")) {
            let start = r.suggestedJPYStart ?? .distantFuture
            for row in r.rows {
                context.insert(LedgerEntry(date: row.date, amount: row.amount, currency: row.date >= start ? "JPY" : "CNY",
                                           kind: row.type == 1 ? 1 : 0, category: row.category, account: row.account,
                                           memo: row.memo, sourceKey: "mymoney:\(row.id)"))
            }
        }
        try? context.save()
    }
}
#endif

#if DEBUG && os(macOS)
import AppKit

/// 仅调试版：启动参数 -snap <名字> 会在 5 秒后把自己的窗口存成图片（放在 App 容器的 tmp 目录）然后退出。
/// 用来在没有屏幕录制权限时检查 Mac 界面。
enum DebugSnapshot {
    @MainActor static func runIfRequested() {
        guard let name = UserDefaults.standard.string(forKey: "snap") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            NSApp.windows.first { $0.isVisible }?.setContentSize(NSSize(width: 1100, height: max(820, UserDefaults.standard.double(forKey: "snapH"))))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            guard let w = NSApp.windows.first(where: { $0.isVisible }) else { return }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
            // 截取自己窗口（CGWindowListCreateImage 在新 SDK 里被标为不可用，用 dlsym 调用）
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
                let fn = unsafeBitCast(sym, to: Fn.self)
                // optionIncludingWindow = 1<<3, imageBoundsIgnoreFraming = 1<<0
                if let img = fn(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue() {
                    let rep = NSBitmapImageRep(cgImage: img)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                }
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
