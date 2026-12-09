#!/bin/zsh
# 汇账本发布脚本
#   scripts/release.sh ios   打包 iPhone 版并上传到 App Store Connect（TestFlight）
#   scripts/release.sh mac   编译 Mac 版并安装到 /Applications
#   scripts/release.sh all   两个都做
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT/HuiLedger.xcodeproj"
SCHEME="HuiLedger"
TEAM="YPWZTKS6R7"
OUT="$ROOT/build/release"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"   # 每次上传的 build 号必须比上次大，用时间戳保证递增
mkdir -p "$OUT"

ios() {
  echo "==> 打包 iPhone 版（build $BUILD_NUMBER）"
  rm -rf "$OUT/HuiLedger-iOS.xcarchive" "$OUT/ios-export"
  # 打包时先不签名（开发签名需要账号里登记过真机），导出上传时再用发布证书签名
  xcodebuild archive \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=iOS' \
    -archivePath "$OUT/HuiLedger-iOS.xcarchive" \
    -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" DEVELOPMENT_TEAM="$TEAM" \
    CODE_SIGNING_ALLOWED=NO \
    | tee "$OUT/ios-archive.log" | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)" || true
  [[ -d "$OUT/HuiLedger-iOS.xcarchive" ]] || { echo "打包失败，详见 $OUT/ios-archive.log"; exit 1; }

  cat > "$OUT/ExportOptions-upload.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST

  echo "==> 上传到 App Store Connect"
  # 用 API 密钥认证上传（不依赖 Xcode 里登录的 Apple ID，账号会话过期也不会失败）
  AC_CONF="$HOME/.appstoreconnect/config.json"
  AUTH_ARGS=()
  if [[ -f "$AC_CONF" ]]; then
    AUTH_ARGS=(
      -authenticationKeyPath "$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$AC_CONF"'"))["key_path"])')"
      -authenticationKeyID "$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$AC_CONF"'"))["key_id"])')"
      -authenticationKeyIssuerID "$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$AC_CONF"'"))["issuer_id"])')"
    )
    echo "    使用 API 密钥认证（$(/usr/bin/python3 -c 'import json;print(json.load(open("'"$AC_CONF"'"))["key_id"])')）"
  else
    echo "    ⚠️ 没找到 $AC_CONF，退回用 Xcode 账号（可能因登录过期失败）"
  fi
  xcodebuild -exportArchive \
    -archivePath "$OUT/HuiLedger-iOS.xcarchive" \
    -exportOptionsPlist "$OUT/ExportOptions-upload.plist" \
    -exportPath "$OUT/ios-export" \
    -allowProvisioningUpdates \
    "${AUTH_ARGS[@]}" \
    | tee "$OUT/ios-upload.log" | grep -E "error|Upload succeeded|EXPORT (SUCCEEDED|FAILED)|Progress" || true
  if grep -qE "EXPORT SUCCEEDED|Upload succeeded" "$OUT/ios-upload.log"; then
    echo "✅ 已上传 build $BUILD_NUMBER。苹果处理大约 5～30 分钟后会出现在 TestFlight。"
    echo "   上传后记得到 ASC 版本页把「ビルド」选成这个新 build，否则提交的还是旧包。"
  else
    echo "❌ 上传失败，详见 $OUT/ios-upload.log"; exit 1
  fi
}

mac() {
  echo "==> 编译 Mac 版"
  xcodebuild build \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination 'platform=macOS' \
    -derivedDataPath "$OUT/mac-dd" \
    -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" DEVELOPMENT_TEAM="$TEAM" \
    | tee "$OUT/mac-build.log" | grep -E "error:|BUILD (SUCCEEDED|FAILED)" || true
  APP="$OUT/mac-dd/Build/Products/Release/汇账本.app"
  [[ -d "$APP" ]] || { echo "编译失败，详见 $OUT/mac-build.log"; exit 1; }
  osascript -e 'quit app "汇账本"' 2>/dev/null || true
  rm -rf "/Applications/汇账本.app"
  cp -R "$APP" /Applications/
  echo "✅ 已安装到 /Applications/汇账本.app"
}

case "${1:-all}" in
  ios) ios ;;
  mac) mac ;;
  all) mac; ios ;;
  *) echo "用法: $0 [ios|mac|all]"; exit 1 ;;
esac
