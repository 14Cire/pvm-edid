#!/bin/bash
# 双击运行：打开 Non（菜单栏里的“侬”）。它会找到接 PVM 的 VGA 转接器，写入 EDID，
# 切到上次用的信号，第一次是 960×720 扩展桌面。源码有改动时会先重新编译。

# 脚本被挪到别处（比如桌面）也能用。
DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "${DIR}/build.sh" ] || DIR="${HOME}/Developer/pvm-edid"
cd "${DIR}" || exit 1

if ! xcode-select -p >/dev/null 2>&1; then
    echo "需要先安装 Xcode Command Line Tools，马上会弹出苹果的安装窗口；装完再双击一次。"
    xcode-select --install
    exit 1
fi

APP=build/Non.app
if [ ! -x "${APP}/Contents/MacOS/Non" ] ||
   [ -n "$(find src build.sh PVM-D14L5J_v3.bin -newer "${APP}/Contents/MacOS/Non" -print -quit)" ]; then
    ./build.sh || { echo; echo "没有编译成功，原因见上面。"; exit 1; }
    pkill -x Non && sleep 2      # 换上刚编译的
fi

open "${APP}" && echo && echo "好了，看菜单栏里的“侬”。这个窗口可以关掉。"
