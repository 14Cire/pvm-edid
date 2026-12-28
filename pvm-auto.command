#!/bin/bash
# 双击运行：把 Non 编译好，装进“应用程序”，然后打开。
# 平时直接打开 Non 就行；更新过这个文件夹里的源码之后，再双击一次。

# 脚本被挪到别处（比如桌面）也能用。
DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "${DIR}/build.sh" ] || DIR="${HOME}/Developer/pvm-edid"
cd "${DIR}" || exit 1

if ! xcode-select -p >/dev/null 2>&1; then
    echo "需要先安装 Xcode Command Line Tools，马上会弹出苹果的安装窗口；装完再双击一次。"
    xcode-select --install
    exit 1
fi

APP=/Applications/Non.app
[ -e "${APP}" ] || APP="${HOME}/Applications/Non.app"
if [ ! -x "${APP}/Contents/MacOS/Non" ] ||
   [ -n "$(find src build.sh PVM-D14L5J_v3.bin -newer "${APP}/Contents/MacOS/Non" -print -quit)" ]; then
    ./build.sh install || { echo; echo "没有装成，原因见上面。"; exit 1; }
    APP=/Applications/Non.app
    [ -e "${APP}" ] || APP="${HOME}/Applications/Non.app"
fi

open "${APP}" && echo && echo "好了。以后从“应用程序”里打开 Non，也可以把它拖到程序坞上。这个窗口可以关掉。"
