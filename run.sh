#!/bin/bash
# Manual version of pvm-auto.command: list external outputs, apply the PVM EDID to the one you pick.
cd "$(dirname "$0")" || exit 1

if ! xcode-select -p >/dev/null 2>&1; then
    echo "需要先安装 Xcode Command Line Tools。马上会弹出苹果的安装窗口，装完后再运行一次同一条命令。"
    xcode-select --install
    exit 1
fi

if [ ! -x ./pvm-edid ] || [ pvm-edid.m -nt pvm-edid ]; then
    echo "正在编译 pvm-edid ……"
    clang -fobjc-arc -framework Foundation -framework IOKit -framework CoreGraphics -o pvm-edid pvm-edid.m || exit 1
fi

echo
echo "外接显示器列表："
./pvm-edid list || exit 1
echo
echo "PVM 那一路就是标着 <- 的那一个（转换头 vendor 0x4f2e，或已经是 PVM EDID）。"
read -r -p "输入它前面的编号，然后按回车（直接回车则取消）： " N
[ -z "$N" ] && { echo "已取消，什么都没改。"; exit 0; }

./pvm-edid apply "$N" PVM-D14L5J_v3.bin || exit 1
echo
echo "完成。屏幕可能会闪一下。接着运行 ./pvm-edid extend 960x720，或者直接双击 pvm-auto.command。"
echo "恢复原状：  $(pwd)/pvm-edid reset $N"
echo "重启或重新插拔后，要再运行一次这条命令。"
