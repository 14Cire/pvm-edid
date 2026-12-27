#!/bin/bash
# 双击运行：找到接 PVM 的 VGA 转接器（"Non"、"DP2…"，或以前选过的），把它设成
# PVM-D14L5J，再切到 960×720 扩展桌面。重启或重新插拔转接器之后，再双击一次即可。
# 遇到不认识的新转接器会让你选一次；成功后记进 adapters.txt，以后自动识别。

EDID=PVM-D14L5J_v3.bin
MODE=960x720

# 脚本被挪到别处（比如桌面）也能用。
DIR="$(cd "$(dirname "$0")" && pwd)"
[ -f "${DIR}/pvm-edid.m" ] || DIR="${HOME}/Developer/pvm-edid"
cd "${DIR}" || exit 1

finish() {
    echo
    if [ "$1" -eq 0 ]; then
        echo "好了，这个窗口可以关掉。"
    else
        echo "没有完成，原因见上面。"
    fi
    exit "$1"
}

# 每次检查都是新进程，能看到最新的显示器列表；最多等 20 秒。
wait_for_pvm() {
    for _ in $(seq 1 20); do
        ./pvm-edid present && return 0
        sleep 1
    done
    return 1
}

# 列出外接输出，让用户选。结果放在 N 里；取消则退出。
choose() {
    echo
    echo "现在的外接输出："
    ./pvm-edid list || { echo "Mac 没看到任何外接输出，检查转接器有没有插好。"; finish 1; }
    echo
    echo "选接 PVM 的那个 VGA 转接器，不要选普通显示器。"
    read -r -p "输入方括号里的编号，按回车（直接回车则取消）： " N
    [ -z "${N}" ] && { echo "已取消，什么都没改。"; exit 0; }
    case "${N}" in *[!0-9]*) echo "要输入数字编号。"; finish 1 ;; esac
}

# 给输出 N 写入 EDID，等 PVM 出现；没出现就还原。
try_output() {
    ./pvm-edid apply "${N}" "${EDID}" || return 1
    wait_for_pvm && return 0
    echo "等了 20 秒，输出 [${N}] 上没有出现 PVM，已把它还原。"
    ./pvm-edid reset "${N}"
    return 1
}

if ! xcode-select -p >/dev/null 2>&1; then
    echo "需要先安装 Xcode Command Line Tools，马上会弹出苹果的安装窗口；装完再双击一次。"
    xcode-select --install
    exit 1
fi

if [ ! -x ./pvm-edid ] || [ pvm-edid.m -nt pvm-edid ]; then
    echo "正在编译 pvm-edid ……"
    clang -fobjc-arc -framework Foundation -framework IOKit -framework CoreGraphics -o pvm-edid pvm-edid.m || finish 1
fi

# 留一份记录，出问题时可以直接拿来看。
{ date; ./pvm-edid list; } > last-list.txt 2>&1

echo "① 写入 EDID（${EDID}）"
if ./pvm-edid present; then
    echo "PVM 已在线，跳过写入。"
else
    N="$(./pvm-edid find)"
    if [ -n "${N}" ]; then
        echo "转接器是输出 [${N}]。"
        try_output || finish 1
    else
        echo "没能自动认出转接器。"
        choose
        IDS="$(./pvm-edid ids "${N}")"   # 要在写入之前读，写入后就变成 PVM 的了
        try_output || finish 1
        if [ -z "${IDS}" ]; then
            echo "这个转接器没有自己的 EDID，记不住，下次可能还要再选一次。"
        elif ! grep -qiF "${IDS}" adapters.txt 2>/dev/null; then
            echo "${IDS}" >> adapters.txt
            echo "已记住这个转接器（${IDS}），以后自动识别。"
        fi
    fi
fi
sleep 2   # 让 macOS 先给新显示器选完默认模式，再改

echo
echo "② 切到 ${MODE} 扩展桌面"
./pvm-edid extend "${MODE}"
rc=$?

if [ "${rc}" -eq 3 ]; then
    echo
    echo "现在生效的 EDID 里没有 ${MODE}，重新写入 ${EDID} 再试一次……"
    ./pvm-edid attach "${EDID}" --reapply || finish 1
    sleep 3   # 等旧的那一路先断开
    wait_for_pvm || { echo "PVM 没有重新出现。"; finish 1; }
    sleep 2
    ./pvm-edid extend "${MODE}"
    rc=$?
fi

finish "${rc}"
