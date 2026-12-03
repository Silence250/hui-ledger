// 命令行测试：swiftc -o /tmp/ocr_test Tools/ocr_test/main.swift HuiLedger/Services/OCRService.swift HuiLedger/Services/RevolutParser.swift
// 用法：/tmp/ocr_test 图片1 图片2 ...
import Foundation

var all: [ParsedExchange] = []
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let lines = try OCRService.recognizeLines(imageData: data)
    print("==== \((path as NSString).lastPathComponent)")
    lines.forEach { print("  | \($0)") }
    let items = RevolutParser.parse(lines: lines)
    for p in items {
        print("  => [\(p.kind.rawValue)] date=\(p.date.map { "\($0)" } ?? "nil") cny=\(p.cny ?? -1) jpy=\(p.jpy ?? -1) rate=\(p.quotedRate ?? -1) fee=\(p.feeJPY) complete=\(p.isComplete)")
    }
    all += items
}
print("==== 合并后")
for p in RevolutParser.merge(all) {
    print("  \(p.date.map { "\($0)" } ?? "无日期")  ¥\(p.cny ?? 0) 元  ←  ¥\(p.jpy ?? 0) 日元  实际汇率 \(p.effectiveRate.map { String(format: "%.4f", $0) } ?? "-")  \(p.kind.rawValue)")
}
