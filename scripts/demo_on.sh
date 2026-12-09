#!/bin/zsh
# 打开「演示数据库」版 App（假数据），用来在手机上录制审核用的视频。
# 只读写 tmp/<STORE>.store，绝对不碰真实数据库 default.store。
#
# ⚠️ 录制前务必先做这一步，否则演示数据和你的真实数据会混在一起：
#    iPhone 上长按 App 图标 → 「App を削除」→ 从 TestFlight 重新安装（手机上变成空库）
#    然后再跑这个脚本，同步过去的就是「纯演示数据」。
#
# 用法：
#   scripts/demo_on.sh                 日语演示数据 + 允许同步（录制用）
#   LANG_CODE=en scripts/demo_on.sh    英语演示数据
#   NOSYNC=1 scripts/demo_on.sh        禁用局域网同步（只在 Mac 上看看，不推给手机）
#
# 关掉：scripts/demo_off.sh
set -u

# 解析软链接（方便从任何目录直接跑 demo_on.sh）
SELF="$0"
while [ -L "$SELF" ]; do
  LINK=$(readlink "$SELF")
  [[ "$LINK" == /* ]] && SELF="$LINK" || SELF="$(cd "$(dirname "$SELF")" && pwd)/$LINK"
done
cd "$(dirname "$SELF")/.."
LANG_CODE=${LANG_CODE:-ja}
STORE=${STORE:-aotest}
NOSYNC=${NOSYNC:-0}

APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/HuiLedger-*/Build/Products/Debug/*.app 2>/dev/null | head -1)
if [ -z "$APP" ]; then
  echo "没找到 Debug 版 App，先编译："
  echo "  xcodebuild -project HuiLedger.xcodeproj -scheme HuiLedger -destination 'platform=macOS' -configuration Debug build"
  exit 1
fi

# 关掉已在跑的（含正式版），避免两个窗口搞混
pkill -f "Build/Products/Debug/汇账本.app" 2>/dev/null || true
pkill -f "Build/Products/Release/汇账本.app" 2>/dev/null || true
sleep 1

CONTAINER="$HOME/Library/Containers/com.chenxilin.HuiLedger/Data/tmp"
SYNC_ARG=""
[ "$NOSYNC" = "1" ] && SYNC_ARG="-noSync YES"

# 第一次：把演示数据灌进独立的库（之后直接复用）
if [ ! -f "$CONTAINER/$STORE.store" ]; then
  echo "首次启动：正在生成演示数据（语言 $LANG_CODE）…"
  open -n "$APP" --args -debugStore "$STORE" -appLanguage "$LANG_CODE" -testDemoData YES -demoExit YES $=SYNC_ARG
  for i in {1..30}; do
    [ -f "$CONTAINER/$STORE.store" ] && break
    sleep 1
  done
  sleep 6
  pkill -f "Build/Products/Debug/汇账本.app" 2>/dev/null || true
  sleep 1
fi

echo "启动演示版（库：$STORE.store，语言：$LANG_CODE，同步：$([ "$NOSYNC" = "1" ] && echo 关闭 || echo 开启)）"
open -n "$APP" --args -debugStore "$STORE" -appLanguage "$LANG_CODE" $=SYNC_ARG

echo ""
if [ "$NOSYNC" = "1" ]; then
  echo "已禁用同步：演示数据只在这台 Mac 上，不会推到手机。"
else
  echo "现在在 iPhone 上打开 App 就会自动同步 → 手机上是演示数据（手机上请先删掉 App 重装，保证是空库）。"
fi
echo ""
echo "录完后恢复手机真实数据："
echo "  1) iPhone 长按图标删除 App → 从 TestFlight 重新安装"
echo "  2) scripts/demo_off.sh        （会顺带核对真实库条数）"
echo "  3) 打开正式版 /Applications/汇账本.app，同步 → 真实数据回来"
