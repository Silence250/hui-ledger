import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 配色：暖米色底 + 更浅的卡片，和图标的杏色呼应；深色模式用暖深灰
extension Color {
    static let appBackground = Color(light: (0.965, 0.937, 0.894), dark: (0.110, 0.102, 0.090))
    static let appCard = Color(light: (1.000, 0.992, 0.976), dark: (0.165, 0.153, 0.137))

    init(light: (Double, Double, Double), dark: (Double, Double, Double)) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        self.init(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }
}

/// 全 App 统一的列表：暖色背景 + 分组卡片（Mac 上也是卡片样式，不再是整片白）
struct AppList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        #if os(macOS)
        Form { Group { content }.listRowBackground(Color.appCard) }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
        #else
        List { Group { content }.listRowBackground(Color.appCard) }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
        #endif
    }
}

/// 搜索结果可能上千条，保留系统 List（懒加载），只换背景色
struct AppPlainList<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        List { content }
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
    }
}

extension View {
    /// 窗口/导航栏也用同一个背景色，避免顶部一条白
    func appChrome() -> some View {
        #if os(macOS)
        return self
            .background(Color.appBackground)
            .toolbarBackground(Color.appBackground, for: .windowToolbar)
            .toolbarBackground(.visible, for: .windowToolbar)
        #else
        return self
            .toolbarBackground(Color.appBackground, for: .navigationBar)
        #endif
    }
}
