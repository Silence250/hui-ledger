import SwiftUI
import Charts

/// 分类占比：环形图 + 下面的排行（颜色、分类、占比、金额、笔数）
/// 鼠标点/手指按住扇形，或点下面的某一行，会高亮该分类并在圆心显示它的金额
struct CategoryPieSection: View {
    let title: LocalizedStringKey
    let entries: [LedgerEntry]      // 已经筛选好的：只含支出、同一币种
    let currency: String
    var maxSlices = 9               // 超过的合并成「其余」

    @State private var pinned: String?      // 点下面的分类（或手机上点扇形）选中的，会一直保持
    @State private var hovered: String?     // Mac 鼠标正停在上面的扇形，移开就清掉
    @State private var angleValue: Double?

    struct Slice: Identifiable {
        var id: String { name }
        let name: String
        let amount: Double
        let count: Int
    }

    private var slices: [Slice] {
        var amount: [String: Double] = [:], count: [String: Int] = [:]
        for e in entries {
            let c = e.category.isEmpty ? "其他支出" : e.category
            amount[c, default: 0] += e.amount
            count[c, default: 0] += 1
        }
        let sorted = amount.map { Slice(name: $0.key, amount: $0.value, count: count[$0.key] ?? 0) }
            .filter { $0.amount > 0 }
            .sorted { $0.amount > $1.amount }
        guard sorted.count > maxSlices else { return sorted }
        let head = Array(sorted.prefix(maxSlices - 1))
        let rest = sorted.dropFirst(maxSlices - 1)
        return head + [Slice(name: "其余", amount: rest.reduce(0) { $0 + $1.amount }, count: rest.reduce(0) { $0 + $1.count })]
    }

    var body: some View {
        let items = slices
        let total = items.reduce(0) { $0 + $1.amount }
        let selected = hovered ?? pinned
        let current = items.first { $0.name == selected }

        Section {
            if items.isEmpty {
                Text("没有支出记录").foregroundStyle(.secondary)
            } else {
                Chart(items) { s in
                    SectorMark(angle: .value("金额", s.amount),
                               innerRadius: .ratio(0.58),
                               outerRadius: .ratio(selected == s.name ? 1.0 : 0.93),
                               angularInset: 1.2)
                        .cornerRadius(3)
                        .foregroundStyle(CategoryColor.of(s.name))
                        .opacity(selected == nil || selected == s.name ? 1 : 0.35)
                }
                .chartLegend(.hidden)
                .chartAngleSelection(value: $angleValue)
                .chartBackground { proxy in
                    GeometryReader { geo in
                        if let frame = proxy.plotFrame {
                            let r = geo[frame]
                            VStack(spacing: 2) {
                                Text(current.map { Fmt.category($0.name) } ?? L("合计")).font(.caption).foregroundStyle(.secondary)
                                Text(Fmt.money(current?.amount ?? total, currency))
                                    .font(.headline).monospacedDigit()
                                    .minimumScaleFactor(0.6).lineLimit(1)
                                if let c = current {
                                    Text(Self.percent(c.amount, total)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: r.width * 0.5)
                            .position(x: r.midX, y: r.midY)
                        }
                    }
                }
                .frame(height: 230)
                .padding(.vertical, 6)
                .onChange(of: angleValue) { _, v in
                    // 只在落到的扇形真的变了时才更新，鼠标在同一块里移动不会反复刷新
                    let name = Self.slice(at: v, in: items)
                    #if os(macOS)
                    if hovered != name { hovered = name }
                    #else
                    if let name, pinned != name { pinned = name }
                    #endif
                }
                .animation(.easeOut(duration: 0.15), value: selected)

                ForEach(items) { s in
                    Button {
                        pinned = (pinned == s.name ? nil : s.name)
                    } label: {
                        HStack(spacing: 8) {
                            Circle().fill(CategoryColor.of(s.name)).frame(width: 10, height: 10)
                            Text(Fmt.category(s.name))
                            Text("\(s.count) 笔").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(Self.percent(s.amount, total))
                                .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                                .frame(minWidth: 48, alignment: .trailing)
                            Text(Fmt.money(s.amount, currency)).monospacedDigit()
                                .frame(minWidth: 96, alignment: .trailing)
                        }
                        .fontWeight(selected == s.name ? .semibold : .regular)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: {
            Text(title)
        } footer: {
            if !items.isEmpty { Text("鼠标移到扇形上（手机上点扇形）或点下面的分类，可以单独看它的金额和占比") }
        }
        .onChange(of: entries.count) { _, _ in pinned = nil; hovered = nil }
    }

    /// 角度选中的值（从 0 累加的金额）落在哪个分类上
    static func slice(at value: Double?, in items: [Slice]) -> String? {
        guard let value else { return nil }
        var acc = 0.0
        for s in items {
            acc += s.amount
            if value <= acc { return s.name }
        }
        return items.last?.name
    }

    static func percent(_ v: Double, _ total: Double) -> String {
        guard total > 0 else { return "0%" }
        let p = v / total * 100
        return p < 1 ? String(format: "%.1f%%", p) : String(format: "%.0f%%", p)
    }
}

/// 每个分类固定一个颜色，月和年的图里同一分类颜色一致
enum CategoryColor {
    private static let fixed: [String: Color] = [
        "餐饮": Color(red: 0.89, green: 0.45, blue: 0.20),
        "超市购物": Color(red: 0.16, green: 0.55, blue: 0.40),
        "咖啡饮料": Color(red: 0.55, green: 0.38, blue: 0.26),
        "交通": Color(red: 0.20, green: 0.45, blue: 0.75),
        "日用品": Color(red: 0.40, green: 0.70, blue: 0.70),
        "一天开销": Color(red: 0.62, green: 0.62, blue: 0.55),
        "房租": Color(red: 0.55, green: 0.30, blue: 0.60),
        "水电网费": Color(red: 0.30, green: 0.70, blue: 0.90),
        "话费": Color(red: 0.45, green: 0.50, blue: 0.85),
        "保险税费": Color(red: 0.35, green: 0.35, blue: 0.45),
        "医疗": Color(red: 0.85, green: 0.30, blue: 0.35),
        "衣服": Color(red: 0.90, green: 0.55, blue: 0.70),
        "网购": Color(red: 0.95, green: 0.70, blue: 0.20),
        "家居数码": Color(red: 0.50, green: 0.60, blue: 0.30),
        "学习": Color(red: 0.25, green: 0.30, blue: 0.60),
        "娱乐": Color(red: 0.75, green: 0.45, blue: 0.85),
        "人情往来": Color(red: 0.80, green: 0.25, blue: 0.55),
        "还款": Color(red: 0.60, green: 0.20, blue: 0.20),
        "其他支出": Color(red: 0.70, green: 0.68, blue: 0.64),
        "其余": Color(red: 0.80, green: 0.78, blue: 0.74),
    ]
    private static let spare: [Color] = [.teal, .indigo, .mint, .brown, .cyan, .pink, .purple, .yellow]

    static func of(_ name: String) -> Color {
        if let c = fixed[name] { return c }
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return spare[h % spare.count]
    }
}
