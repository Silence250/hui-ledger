#!/bin/zsh
# 在 iOS 模拟器上录一段 App 演示视频（App Store 审核用）。
# 打开后你直接在模拟器窗口里用鼠标操作，录的是真实点按过程。
#
# 用法：
#   scripts/demo_record.sh              开始录，按回车结束
#   scripts/demo_record.sh 240          最多录 240 秒（到时会自动停）
#
# 环境变量：
#   UDID=...       指定模拟器（默认 iPhone 17 Pro Max）
#   LANG_CODE=en   演示数据语言（默认 ja）
#   RESEED=1       重新灌一遍演示数据（想换语言、或上一条录坏了用）
#   OUT=/path.mp4  输出路径
set -u

# 解析软链接
SELF="$0"
while [ -L "$SELF" ]; do
  LINK=$(readlink "$SELF")
  [[ "$LINK" == /* ]] && SELF="$LINK" || SELF="$(cd "$(dirname "$SELF")" && pwd)/$LINK"
done
cd "$(dirname "$SELF")/.."

UDID=${UDID:-518F4F2F-784B-4AB5-9CD3-628FC7AA00E5}   # iPhone 17 Pro Max
LANG_CODE=${LANG_CODE:-ja}
MAX=${1:-300}
RESEED=${RESEED:-0}
OUT=${OUT:-$HOME/Downloads/HuiLedger_AppStore/審査用スクリーンレコーディング.mp4}
BUNDLE=com.chenxilin.HuiLedger

mkdir -p "$(dirname "$OUT")"

# ---- 0) 安全检查：Mac 上的 App 必须关着 ----
# 模拟器里的演示 App 如果和数据真机同步过，会把演示数据合进真实库。
if pgrep -f "Applications/汇账本.app" >/dev/null 2>&1; then
  echo "⚠️  /Applications 里的正式版还开着，先关掉再录（避免同步串数据）："
  echo "    osascript -e 'quit app \"汇账本\"'"
  exit 1
fi

# ---- 1) 启动模拟器 ----
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || xcrun simctl boot "$UDID" >/dev/null 2>&1
xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1

# ---- 2) 确认 App 已装 ----
if ! xcrun simctl get_app_container "$UDID" "$BUNDLE" data >/dev/null 2>&1; then
  echo "模拟器里没装 App，先编译安装："
  echo "  xcodebuild -project HuiLedger.xcodeproj -scheme HuiLedger \\"
  echo "    -destination 'id=$UDID' -configuration Debug -derivedDataPath /tmp/hl-dd build"
  echo "  xcrun simctl install $UDID /tmp/hl-dd/Build/Products/Debug-iphonesimulator/汇账本.app"
  exit 1
fi

CONTAINER=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
DEFAULT_STORE="$CONTAINER/Library/Application Support/default.store"

# ---- 3) 灌演示数据到「默认库」 ----
# ★ 关键：从主屏幕点图标启动时不会带 -debugStore，用的是默认库。
#   所以演示数据必须灌进默认库，否则录出来是个空 App（¥0、データがありません）。
if [ "$RESEED" = "1" ] || [ ! -f "$DEFAULT_STORE" ]; then
  echo "① 正在生成演示数据（语言 $LANG_CODE）…"
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  rm -f "$DEFAULT_STORE"*
  sleep 1
  xcrun simctl launch --console-pty "$UDID" "$BUNDLE" \
    -testDemoData YES -demoIntoReal YES -appLanguage "$LANG_CODE" \
    -demoExit YES -noSync YES 2>&1 | grep "^DEMO  " | head -1
  sleep 2
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
  sleep 1
fi

# ---- 4) 核对：点图标启动后真的有数据 ----
echo "② 核对演示数据…"
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null 2>&1
sleep 7
xcrun simctl io "$UDID" screenshot /tmp/demo_verify.png >/dev/null 2>&1
if /tmp/ocrbin/ocrtool /tmp/demo_verify.png 2>/dev/null | grep -q "合計\|資産"; then
  echo "   ✓ 有数据，可以录"
else
  echo "   ✗ 看起来是空 App。退出重来：RESEED=1 scripts/demo_record.sh"
  exit 1
fi

# ---- 5) 关掉 App 回主屏幕，开始录 ----
echo "③ 回到主屏幕，开始录制 → $OUT"
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
sleep 2
open -a Simulator
sleep 1

rm -f "$OUT"
xcrun simctl io "$UDID" recordVideo --codec=h264 --force "$OUT" &
RECPID=$!
sleep 2
open -a Simulator          # 置顶，否则画面不刷新录不到东西

cat <<'STEPS'

========== 现在马上点！顺序如下（总共约 2 分钟）==========

 0. 先左右轻扫一下主屏幕（让画面动起来，否则开头几秒录不进去）
 1. 立刻点「家計簿お金管理」图标启动
 2. 「概要」停 3 秒，往上滑两下，让人看到月度明细、股票资产
 3. 底部「家計簿」→ 停 2 秒（能看到本月合计、分类占比）
 4. 右上方「＋」→ 金额输 1200 → 选分类「外食」→ 保存
 5. 返回「家計簿」，点右上信用卡图标（还款）
    → 点「＋」→ 借入総額 50000、年利 5、回数 12 → 保存
    → 点开这笔，展示返済予定
 6. 返回，底部「両替」→ 右上「＋」（手动添加）
    → 先填「支払った円」30000、再填「受け取った人民元」1400 → 保存
      （★ 别去改レート欄，让 App 自己算；否则会算出 1元=0.0025 这种怪数）
    → 列表里展示加权平均汇率
 7. 底部「アシスタント」→ 停 3 秒（汇率走势、30/90 日高低、目标汇率）
 8. 底部「概要」→ 右上齿轮（设置）→ 语言切 English → 再切回日本語 → 返回
 9. 停 2 秒，结束

★ 每页停 2~3 秒。数字要像正常记账：円 30000 ↔ 元 1400（约 1元=21円）。
STEPS

echo ""
if [ -t 0 ]; then
  echo "录完了就按【回车】结束（不按的话最多录 $MAX 秒）…"
  ( sleep "$MAX"; kill -INT $RECPID 2>/dev/null ) &
  WATCH=$!
  read -r _
  kill $WATCH 2>/dev/null || true
else
  echo "非交互模式：录 $MAX 秒后自动结束…"
  sleep "$MAX"
fi

kill -INT $RECPID 2>/dev/null || true
wait $RECPID 2>/dev/null || true
sleep 1

if [ -f "$OUT" ]; then
  SIZE=$(du -h "$OUT" | cut -f1)
  DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT" 2>/dev/null | awk -F. '{print $1}')
  W=$(ffprobe -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$OUT" 2>/dev/null)
  H=$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$OUT" 2>/dev/null)
  echo ""
  echo "✅ 录好了：$OUT"
  echo "   大小 $SIZE，时长 ${DUR:-?} 秒，画面 ${W:-?}×${H:-?}"
  open -R "$OUT"
else
  echo "❌ 没生成文件，检查模拟器是否在运行"
  exit 1
fi
