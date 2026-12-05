# 发布汇账本

项目：团队 YPWZTKS6R7，Bundle ID `com.chenxilin.HuiLedger`，App 名称「汇账本」。
通用流程和 Apple 常见失败见 `~/.claude/skills/release/SKILL.md`，这里只记本项目的。

## 步骤

1. 先确认能编译：
   ```
   xcodebuild -project HuiLedger.xcodeproj -scheme HuiLedger -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO 2>&1 | grep -E "error:|BUILD"
   ```
2. `scripts/release.sh ios`（只 iPhone / TestFlight）、`mac`（只 Mac）、`all`（都做，默认）。耗时几分钟。
3. 汇报：iPhone 告诉 build 号，苹果处理 5～30 分钟后在 TestFlight 里点「更新」；Mac 已安装到 /Applications/汇账本.app。

日志：`build/release/` 下的 `ios-archive.log`、`ios-upload.log`、`mac-build.log`。

## App Store Connect 网页操作：用 `scripts/asc/asc.py`

用户不想自己在网页上摸索，凡是 App Store Connect 的设置优先用这个脚本（API + 弹对话框让用户做决定）：
- `python3 scripts/asc/asc.py setup`：第一次用，引导生成并登记 API 密钥（存在 `~/.appstoreconnect/`，不进仓库）
- `status`：看 App 和上传的版本是否处理完
- `testflight`：建内部测试组并把用户加为测试员
- `bundle-id` / `new-app`：登记 Bundle ID / 新建 App（API 不允许建 App 时会打开网页并列出每一栏填什么）

这些命令会在用户屏幕上弹对话框，运行前先告诉用户「马上会弹出窗口」，timeout 设到 600000。
`~/.appstoreconnect/config.json` 不存在时先 `setup`。

## 注意
- 版本号（MARKETING_VERSION）在 `HuiLedger.xcodeproj/project.pbxproj`，Debug/Release 两处都要改。
- 已设置 `ITSAppUsesNonExemptEncryption = NO`。
