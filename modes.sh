#!/bin/bash
# List every display mode macOS has for the PVM (including hidden "unsafe" ones) and switch to one.
cd "$(dirname "$0")" || exit 1

if [ ! -x ./pvm-edid ] || [ pvm-edid.m -nt pvm-edid ]; then
    echo "正在编译 pvm-edid ……"
    clang -fobjc-arc -framework Foundation -framework IOKit -framework CoreGraphics -o pvm-edid pvm-edid.m || exit 1
fi

echo
./pvm-edid modes || { echo; echo "没找到 PVM。如果重启或重新插拔过，先双击一次 pvm-auto.command（或运行 run.sh）再来。"; exit 1; }
echo
echo "冒号前的数字是模式编号。日常桌面用 960x720 那一行。"
read -r -p "输入要切换的模式编号，然后按回车（直接回车则取消）： " M
[ -z "$M" ] && { echo "已取消，什么都没改。"; exit 0; }

./pvm-edid setmode "$M"
echo
echo "如果 PVM 黑屏或不同步：再运行一次这个脚本，选回 1280x720 那一行；或者拔掉转换头重插。"
