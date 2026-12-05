import SwiftUI
import ObjectiveC

/// App 内可选的界面语言（和系统语言无关，在「设置」里切换，默认日语）
enum AppLanguage: String, CaseIterable, Identifiable {
    case ja
    case en
    case zh = "zh-Hans"

    var id: String { rawValue }
    /// 用该语言自己的写法显示，任何语言下都认得出来
    var nativeName: String {
        switch self {
        case .ja: "日本語"
        case .en: "English"
        case .zh: "简体中文"
        }
    }
}

enum L10n {
    static let storageKey = "appLanguage"

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .ja
    }

    static var locale: Locale { Locale(identifier: current.rawValue) }

    nonisolated(unsafe) private static var bundles: [String: Bundle] = [:]

    /// 当前语言的 .lproj（Localizable.xcstrings 编译后生成）
    static var bundle: Bundle? {
        let id = current.rawValue
        if let b = bundles[id] { return b }
        guard let path = Bundle.main.path(forResource: id, ofType: "lproj"), let b = Bundle(path: path) else { return nil }
        bundles[id] = b
        return b
    }

    /// 让整个 App 都用设置里选的语言：
    /// SwiftUI 只在主窗口按 environment 的 locale 翻译，弹出的表单、对话框、菜单会按系统语言翻译，
    /// 所以把 Bundle.main 的翻译查找也转到所选语言的 .lproj；同时写 AppleLanguages，下次启动时系统按钮等也跟着变
    static func apply() {
        if object_getClass(Bundle.main) != AppLanguageBundle.self {
            object_setClass(Bundle.main, AppLanguageBundle.self)
        }
        UserDefaults.standard.set([current.rawValue], forKey: "AppleLanguages")
    }
}

/// Bundle.main 换成这个类：查翻译时先查所选语言
private final class AppLanguageBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let b = L10n.bundle {
            return b.localizedString(forKey: key, value: value, table: tableName)
        }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}

/// 代码里拼出来的文字用这个翻译（界面上直接写的 Text("…") 由 SwiftUI 按 environment 的 locale 自动翻译）
/// key 就是中文原文；找不到翻译时原样返回
func L(_ key: String) -> String {
    L10n.bundle?.localizedString(forKey: key, value: key, table: nil) ?? key
}

/// 带参数的版本：L("%lld 笔", n)
func L(_ format: String, _ args: CVarArg...) -> String {
    String(format: L(format), locale: L10n.locale, arguments: args)
}
