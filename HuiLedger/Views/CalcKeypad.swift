import SwiftUI

/// 记账金额用的简易计算器。
///
/// 算式就是一串字符：数字、小数点、运算符「+ − × ÷」。「−」既当减号也当负号
/// （出现在开头或运算符后面时是负号）。先乘除后加减。
enum CalcExpr {
    static let ops: Set<Character> = ["+", "−", "×", "÷"]

    enum Key: Hashable {
        case digit(Character), dot, op(Character), back, clear, percent, sign, equals
    }

    private static func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
    private static func isNumChar(_ c: Character) -> Bool { isDigit(c) || c == "." }

    /// 最后一个数字从哪里开始
    private static func lastNumberStart(_ c: [Character]) -> Int {
        var j = c.count
        while j > 0, isNumChar(c[j - 1]) { j -= 1 }
        return j
    }

    /// 按一个键之后的新算式（「=」由调用方处理）
    static func apply(_ key: Key, to s: String, justEvaluated: Bool) -> String {
        var c = Array(s)
        let j = lastNumberStart(c)
        let num = Array(c[j...])
        switch key {
        case .digit(let d):
            if justEvaluated { return String(d) }
            if num.filter(isDigit).count >= 12 { return s }       // 太长了，不再接受
            if num == ["0"] { c[c.count - 1] = d } else { c.append(d) }
        case .dot:
            if justEvaluated { return "0." }
            if num.contains(".") { return s }
            c.append(contentsOf: num.isEmpty ? ["0", "."] : ["."])
        case .op(let o):
            // 末尾已经是运算符（或负号）就换掉，不叠加
            while let last = c.last, ops.contains(last) { c.removeLast() }
            if c.isEmpty { return o == "−" ? "−" : "" }
            c.append(o)
        case .back:
            if !c.isEmpty { c.removeLast() }
        case .clear:
            return ""
        case .percent:
            guard let v = Double(String(num)), !num.isEmpty else { return s }
            c.replaceSubrange(j..., with: Array(format(v / 100)))
        case .sign:
            guard !num.isEmpty else { return s }
            if j > 0, c[j - 1] == "−" {
                if j - 1 == 0 || ops.contains(c[j - 2]) { c.remove(at: j - 1) }   // 负号 → 去掉
                else { c[j - 1] = "+" }                                           // a−b → a+b
            } else if j > 0, c[j - 1] == "+" {
                c[j - 1] = "−"                                                    // a+b → a−b
            } else {
                c.insert("−", at: j)                                              // 开头、×÷ 后面 → 加负号
            }
        case .equals:
            return s
        }
        return String(c)
    }

    /// 算式 → 结果。末尾多出来的运算符忽略；空的、除以 0 返回 nil。
    static func evaluate(_ s: String) -> Double? {
        let c = Array(s)
        var i = 0
        func readNumber() -> Double? {
            var neg = false
            while i < c.count, c[i] == "−" { neg.toggle(); i += 1 }
            var t = ""
            while i < c.count, isNumChar(c[i]) { t.append(c[i]); i += 1 }
            if t.isEmpty { return nil }
            if t == "." { t = "0" }
            guard let v = Double(t) else { return nil }
            return neg ? -v : v
        }
        guard var term = readNumber() else { return nil }
        var total = 0.0
        while i < c.count {
            let op = c[i]; i += 1
            guard let v = readNumber() else { break }
            switch op {
            case "×": term *= v
            case "÷":
                if v == 0 { return nil }
                term /= v
            case "+": total += term; term = v
            case "−": total += term; term = -v
            default: return nil
            }
        }
        let r = total + term
        guard r.isFinite else { return nil }
        return (r * 1_000_000).rounded() / 1_000_000      // 0.1+0.2 这种浮点尾巴去掉
    }

    /// 算式里有没有运算（只有一个数时按「=」不用改写）
    static func hasOperation(_ s: String) -> Bool {
        let c = Array(s)
        return c.indices.contains { k in ops.contains(c[k]) && k > 0 }
    }

    /// 数字 → 算式文字（不带千分位、小数点固定用「.」，负数用「−」）
    static func format(_ v: Double) -> String {
        if v == 0 { return "0" }
        var t: String
        if v == v.rounded(), abs(v) < 1e15 {
            t = String(format: "%.0f", v)
        } else {
            t = String(format: "%.6f", v)
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
        }
        return t.replacingOccurrences(of: "-", with: "−")
    }

    /// 显示用：整数部分加千分位，例如「53760+172440」→「53,760+172,440」
    static func display(_ s: String) -> String {
        var out = "", run = ""
        func flush() {
            guard !run.isEmpty else { return }
            let parts = run.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            var intPart = Array(parts[0]), grouped = ""
            var n = 0
            while let ch = intPart.popLast() {
                if n > 0, n % 3 == 0 { grouped.insert(",", at: grouped.startIndex) }
                grouped.insert(ch, at: grouped.startIndex); n += 1
            }
            out += grouped
            if parts.count > 1 { out += "." + parts[1] }
            run = ""
        }
        for ch in s {
            if isNumChar(ch) { run.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    /// 电脑键盘的按键 → 计算器按键（Mac 上直接打字用）
    static func key(for press: KeyPress) -> Key? {
        if press.key == .return { return .equals }
        if press.key == .delete || press.key == .deleteForward { return .back }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
              let ch = press.characters.first, press.characters.count == 1 else { return nil }
        switch ch {
        case "0"..."9": return .digit(ch)
        case ".": return .dot
        case "+": return .op("+")
        case "-", "−": return .op("−")
        case "*", "x", "X", "×": return .op("×")
        case "/", "÷": return .op("÷")
        case "%": return .percent
        case "=": return .equals
        case "c", "C": return .clear
        default: return nil
        }
    }
}

/// 计算器样式的按键盘（4 列：⌫ AC % ÷ / 7 8 9 × / 4 5 6 − / 1 2 3 + / ± 0 . =）
struct CalcKeypad: View {
    var onKey: (CalcExpr.Key) -> Void
    /// 手机上右上角的「收起」；nil 就不显示
    var onClose: (() -> Void)? = nil

    private enum Style { case digit, function, op }
    private struct Item: Identifiable {
        let id: String
        let key: CalcExpr.Key
        let style: Style
        var symbol: String? = nil
    }

    private let rows: [[Item]] = [
        [Item(id: "⌫", key: .back, style: .function, symbol: "delete.left"),
         Item(id: "AC", key: .clear, style: .function),
         Item(id: "%", key: .percent, style: .function, symbol: "percent"),
         Item(id: "÷", key: .op("÷"), style: .op, symbol: "divide")],
        [Item(id: "7", key: .digit("7"), style: .digit), Item(id: "8", key: .digit("8"), style: .digit),
         Item(id: "9", key: .digit("9"), style: .digit), Item(id: "×", key: .op("×"), style: .op, symbol: "multiply")],
        [Item(id: "4", key: .digit("4"), style: .digit), Item(id: "5", key: .digit("5"), style: .digit),
         Item(id: "6", key: .digit("6"), style: .digit), Item(id: "−", key: .op("−"), style: .op, symbol: "minus")],
        [Item(id: "1", key: .digit("1"), style: .digit), Item(id: "2", key: .digit("2"), style: .digit),
         Item(id: "3", key: .digit("3"), style: .digit), Item(id: "+", key: .op("+"), style: .op, symbol: "plus")],
        [Item(id: "±", key: .sign, style: .function, symbol: "plus.forwardslash.minus"),
         Item(id: "0", key: .digit("0"), style: .digit),
         Item(id: ".", key: .dot, style: .digit),
         Item(id: "=", key: .equals, style: .op, symbol: "equal")],
    ]

    #if os(macOS)
    private let keyHeight: CGFloat = 40
    private let gap: CGFloat = 8
    #else
    private let keyHeight: CGFloat = 54
    private let gap: CGFloat = 10
    #endif

    var body: some View {
        VStack(spacing: gap) {
            if let onClose {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "chevron.down")
                            .font(.body.weight(.semibold))
                            .frame(width: 44, height: 24)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("收起"))
                }
            }
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: gap) {
                    ForEach(rows[r]) { item in keyButton(item) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, onClose == nil ? 12 : 4)
        .padding(.bottom, 12)
        .background(.bar)
    }

    private func keyButton(_ item: Item) -> some View {
        Button { onKey(item.key) } label: {
            Group {
                if let s = item.symbol {
                    Image(systemName: s)
                } else {
                    Text(verbatim: item.id)
                }
            }
            .font(.system(size: item.style == .digit ? 26 : 22, weight: item.style == .op ? .semibold : .regular, design: .rounded))
            .frame(maxWidth: .infinity, minHeight: keyHeight, maxHeight: keyHeight)
            .foregroundStyle(item.style == .op ? Color.white : Color.primary)
            .background(background(item.style), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(CalcKeyStyle())
        .accessibilityLabel(Text(verbatim: item.id))
    }

    private func background(_ s: Style) -> Color {
        switch s {
        case .op: return .orange
        case .function: return Color.secondary.opacity(0.32)
        case .digit: return Color.secondary.opacity(0.16)
        }
    }
}

/// 按下去变暗一点，像计算器
private struct CalcKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1)
    }
}
