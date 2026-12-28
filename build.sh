#!/bin/bash
# 编译 Non.app（要先装 Xcode 或 Xcode Command Line Tools）。
#   ./build.sh            → build/Non.app
#   ./build.sh install    → 装进“应用程序”，换掉旧的
# 命令行用的 ./pvm-edid 是指向它的快捷方式。
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Non.app
echo "▸ 编译"
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
xcrun clang -fobjc-arc -O2 -Wall -Wextra -Wno-unused-parameter -arch arm64 -mmacosx-version-min=14.0 \
    -framework Cocoa -framework ApplicationServices -framework IOKit -framework Metal -framework QuartzCore \
    -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo -framework ServiceManagement \
    -o "${APP}/Contents/MacOS/Non" src/*.m
cp src/Info.plist "${APP}/Contents/"
cp PVM-D14L5J_v3.bin src/picture.metal "${APP}/Contents/Resources/"

ICONS=build/AppIcon.iconset
rm -rf "${ICONS}"
mkdir -p "${ICONS}"
for s in 16 32 128 256 512; do
    sips -z "${s}" "${s}" src/icon.png --out "${ICONS}/icon_${s}x${s}.png" >/dev/null
    sips -z "$((s * 2))" "$((s * 2))" src/icon.png --out "${ICONS}/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "${ICONS}" -o "${APP}/Contents/Resources/AppIcon.icns"

# 有开发者证书就用它签名：系统认得出这是同一个程序，重新编译后不用再给一次录屏权限。
ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $2; exit }')"
if [ -n "${ID}" ] && codesign --force --sign "${ID}" "${APP}" 2>/dev/null; then
    echo "▸ 已用开发者证书签名"
else
    codesign --force --sign - "${APP}" 2>/dev/null
    echo "▸ 已做本机签名"
fi

if [ "${1:-}" = install ]; then
    DEST=/Applications
    [ -w "${DEST}" ] || DEST="${HOME}/Applications"
    mkdir -p "${DEST}"
    pkill -x Non && sleep 3         # 让开着的那个先把侬收拾好再退出
    if ! rm -rf "${DEST}/Non.app"; then
        echo "✗ 换不掉旧的 Non：到“系统设置 → 隐私与安全性 → App 管理”里打开“终端”，再运行一次。"
        exit 1
    fi
    mv "${APP}" "${DEST}/"          # 不留第二份，免得系统分不清
    APP="${DEST}/Non.app"
    echo "✓ 装好了：${APP}"
else
    echo "✓ 编译好了：${APP}"
fi
ln -sfn "${APP}/Contents/MacOS/Non" pvm-edid
