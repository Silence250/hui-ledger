import Foundation
import UserNotifications

enum NotificationService {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// 重新安排所有借款的还款提醒：还款日前 N 天和当天上午 9 点各提醒一次（排未来 3 个月）
    static func rescheduleRepaymentReminders(loans: [Loan], daysBefore: Int) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { reqs in
            center.removePendingNotificationRequests(withIdentifiers: reqs.map(\.identifier).filter { $0.hasPrefix("due-") })
            let cal = Calendar.current
            var cursor = Date()
            for loan in loans where loan.dueDay > 0 && !loan.isClosed {
                cursor = Date()
                for n in 0..<3 {
                    guard let due = Loan.nextDate(day: loan.dueDay, after: cursor) else { break }
                    cursor = cal.date(byAdding: .day, value: 1, to: due)!
                    let dueAmt = loan.dueAmount(on: due)
                    let amount = dueAmt > 0 ? L("，约 %@", Fmt.cny(dueAmt)) : ""
                    var fires: [(Date, String)] = [(due, L("今天是「%@」的还款日%@", loan.name, amount))]
                    if daysBefore > 0, let pre = cal.date(byAdding: .day, value: -daysBefore, to: due) {
                        fires.append((pre, L("%lld 天后要还「%@」%@，记得提前换好人民币", daysBefore, loan.name, amount)))
                    }
                    for (i, (day, body)) in fires.enumerated() {
                        var c = cal.dateComponents([.year, .month, .day], from: day)
                        c.hour = 9
                        guard let fireDate = cal.date(from: c), fireDate > Date() else { continue }
                        let content = UNMutableNotificationContent()
                        content.title = L("还款提醒")
                        content.body = body
                        content.sound = .default
                        let trigger = UNCalendarNotificationTrigger(dateMatching: c, repeats: false)
                        let id = "due-\(loan.persistentModelID.hashValue)-\(n)-\(i)"
                        center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                    }
                }
            }
        }
    }

    /// 汇率达到目标时推送（每天最多一次）
    static func notifyRateIfNeeded(current: Double, target: Double) {
        guard target > 0, current > 0, current <= target else { return }
        let key = "lastRateAlertDay"
        let today = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        guard UserDefaults.standard.double(forKey: key) != today else { return }
        UserDefaults.standard.set(today, forKey: key)

        let content = UNMutableNotificationContent()
        content.title = L("汇率到目标了")
        content.body = L("现在 1 元 = %@ 日元，已经达到你设的 %@，可以去 Revolut 换了", Fmt.rate(current), Fmt.rate(target))
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "rate-\(today)", content: content, trigger: nil))
    }
}
