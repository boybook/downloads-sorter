#!/bin/zsh
# 构建 Release 并打包成 build/Downloads Sorter.app
# 用法: scripts/build-app.sh [--install | --debug]
#   --install  同时复制到 ~/Applications
#   --debug    用 debug 配置构建到 build/Downloads Sorter (Debug).app
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="1.0.0"
CONFIG=release
APP="build/Downloads Sorter.app"
if [[ "${1:-}" == "--debug" ]]; then
  CONFIG=debug
  APP="build/Downloads Sorter (Debug).app"
fi

swift build -c $CONFIG
BIN="$(swift build -c $CONFIG --show-bin-path)/DownloadsSorter"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DownloadsSorter"

# 图标：Resources/AppIcon.icon 是 Icon Composer 格式（macOS 26 Liquid Glass 分层图标），
# 用 actool 编译成 Assets.car（分层图标，支持深色/着色/透明外观）和 AppIcon.icns（旧系统回退）
xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" \
  --output-format human-readable-text --errors --warnings \
  --output-partial-info-plist build/icon-partial.plist --app-icon AppIcon --include-all-app-icons \
  --development-region zh_CN --target-device mac --minimum-deployment-target 26.0 --platform macosx >/dev/null

cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.boybook.DownloadsSorter</string>
  <key>CFBundleName</key><string>Downloads Sorter</string>
  <key>CFBundleDisplayName</key><string>下载整理</string>
  <key>CFBundleExecutable</key><string>DownloadsSorter</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$(date +%Y%m%d%H%M)</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDownloadsFolderUsageDescription</key><string>需要访问“下载”文件夹来整理文件。</string>
  <key>NSDocumentsFolderUsageDescription</key><string>整理后的文件默认归档到“文稿/下载归档”，需要访问“文稿”文件夹。</string>
  <key>NSDesktopFolderUsageDescription</key><string>规则的目标目录位于“桌面”时需要访问。</string>
</dict>
</plist>
PL

codesign --force --sign - "$APP"
echo "已生成: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/"Downloads Sorter.app"
  cp -R "$APP" ~/Applications/
  echo "已安装到: ~/Applications/Downloads Sorter.app"
fi
