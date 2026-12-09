#!/bin/zsh
# 关掉演示版 App，并检查真实数据库没被动过。
set -u

# 解析软链接（方便从任何目录直接跑 demo_off.sh）
SELF="$0"
while [ -L "$SELF" ]; do
  LINK=$(readlink "$SELF")
  [[ "$LINK" == /* ]] && SELF="$LINK" || SELF="$(cd "$(dirname "$SELF")" && pwd)/$LINK"
done
cd "$(dirname "$SELF")/.."

echo "关闭演示版…"
pkill -f "Build/Products/Debug/汇账本.app" 2>/dev/null || true
sleep 1

REAL="$HOME/Library/Containers/com.chenxilin.HuiLedger/Data/Library/Application Support/default.store"
if [ -f "$REAL" ]; then
  echo ""
  echo "真实数据库："
  printf "  记账 %s 条 / 两替 %s 笔 / 借款 %s 笔 / 还款 %s 笔\n" \
    "$(sqlite3 "$REAL" 'select count(*) from ZLEDGERENTRY;' 2>/dev/null)" \
    "$(sqlite3 "$REAL" 'select count(*) from ZEXCHANGE;' 2>/dev/null)" \
    "$(sqlite3 "$REAL" 'select count(*) from ZLOAN;' 2>/dev/null)" \
    "$(sqlite3 "$REAL" 'select count(*) from ZREPAYMENT;' 2>/dev/null)"
fi

echo ""
echo "恢复手机上的真实数据："
echo "  1) iPhone 长按图标删除 App → 从 TestFlight 重新安装（清掉演示数据）"
echo "  2) 打开正式版 /Applications/汇账本.app"
echo "  3) 两台设备同一 Wi-Fi、都开着 App → 自动/手动同步 → 真实数据回来"
echo ""
echo "演示库还留在 tmp/ 里，下次 scripts/demo_on.sh 直接复用。"
