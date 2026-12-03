import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Query private var loans: [Loan]
    @AppStorage("dueReminderDaysBefore") private var daysBefore = 3
    @Environment(\.modelContext) private var context
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView()
                .tabItem { Label("概览", systemImage: "chart.pie") }.tag(0)
            ExchangeListView()
                .tabItem { Label("兑换", systemImage: "yensign.arrow.trianglehead.counterclockwise.rotate.90") }.tag(1)
            LoanListView()
                .tabItem { Label("还款", systemImage: "creditcard") }.tag(2)
            LedgerView()
                .tabItem { Label("记账", systemImage: "list.bullet.rectangle") }.tag(3)
            AssistantView()
                .tabItem { Label("助理", systemImage: "bell.badge") }.tag(4)
        }
        .appChrome()
        #if DEBUG
        .onAppear {
            DebugSeed.runIfRequested(context: context)
            tab = DebugSeed.initialTab
            #if os(macOS)
            DebugSnapshot.runIfRequested()
            #endif
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                NotificationService.rescheduleRepaymentReminders(loans: loans, daysBefore: daysBefore)
            }
            #if os(iOS)
            if phase == .background { RateChecker.schedule() }
            #endif
        }
    }
}

/// 金额输入框：左边标题，右边输入，0 时显示为空
struct AmountField: View {
    let title: String
    @Binding var value: Double
    var suffix: String = ""

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: Binding<Double?>(get: { value == 0 ? nil : value }, set: { value = $0 ?? 0 }),
                          format: .number, prompt: Text("0"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.decimalPad)
                    #endif
                if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary) }
            }
        }
    }
}

extension View {
    /// 统一表单样式：Mac 上默认的表单是左右两列对齐，很怪，统一成分组卡片样式
    func sheetForm(minHeight: CGFloat = 420) -> some View {
        self.formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(Color.appBackground)
            #if os(macOS)
            .frame(minWidth: 460, idealWidth: 500, minHeight: minHeight)
            #endif
    }

    /// 删除确认
    func deleteConfirm(_ isPresented: Binding<Bool>, title: String = "确定删除这笔记录？", action: @escaping () -> Void) -> some View {
        confirmationDialog(title, isPresented: isPresented, titleVisibility: .visible) {
            Button("删除", role: .destructive, action: action)
            Button("取消", role: .cancel) {}
        } message: { Text("删除后无法恢复") }
    }
}

/// 两列的小数据格
struct StatCell: View {
    let title: String
    let value: String
    var sub: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
            if let sub { Text(sub).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
