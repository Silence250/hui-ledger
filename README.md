# 汇账本（HuiLedger）

在日本打工、用 Revolut 换人民币还款的个人记账 App。iPhone + Mac，SwiftUI + SwiftData。

## 功能
- **兑换**：Revolut 截图识别（本机 Vision OCR，支持详情页 / 聊天列表页，多图自动去重合并），按月统计日元、人民币、加权平均汇率、手续费
- **还款**：多笔借款各自记录，每月还款日提醒
- **记账**：日常收支，日元 / 人民币；可导入随手记 `mymoney.sqlite`（自动修复文件头、自动识别“人民币→日元”切换日期）
- **助理**：欧洲央行参考汇率走势、近 30/90 天高低位、按你过去的 Revolut 加价估算当前实际汇率、目标汇率推送、后台定时检查

## 运行
用 Xcode 打开 `HuiLedger.xcodeproj`，选 iPhone 或 My Mac 运行。团队已设为 YPWZTKS6R7。

## 测试工具
- `Tools/ocr_test/main.swift`：命令行跑截图识别
  `swiftc -o /tmp/ocr_test Tools/ocr_test/main.swift HuiLedger/Services/OCRService.swift HuiLedger/Services/RevolutParser.swift && /tmp/ocr_test 截图...`
- 调试版启动参数 `-seedDir <目录> -demoTab <0-4>`：自动导入目录里的截图和 mymoney.sqlite（仅 DEBUG）

## 以后
- iCloud 同步：在 Xcode 的 Signing & Capabilities 加 iCloud → CloudKit，模型已兼容
