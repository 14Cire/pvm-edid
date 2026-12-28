#!/bin/bash
# Builds the app, checks the arithmetic, then runs the real app against a fake PVM (a virtual
# screen with its ids) and saves pictures of what each display shows.
#   tests/run.sh [output folder]
# Needs the Screen Recording and Accessibility permissions for the terminal it runs in.
# Do not run it on the Mac you are using: it deletes Non's settings and quits a running Non.
cd "$(dirname "$0")/.." || exit 1
OUT="${1:-build/test}"
mkdir -p "${OUT}" build
rc=0

./build.sh || exit 1
FW="-framework Cocoa -framework IOKit -framework Metal -framework QuartzCore -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo"
CC="xcrun clang -fobjc-arc -Wall ${FW}"
${CC} -o build/selftest tests/selftest.m src/layout.m src/pattern.m src/picture.m src/pvm.m || exit 1
for t in fakepvm card shot; do ${CC} -o "build/${t}" "tests/${t}.m" || exit 1; done

echo "== arithmetic and shader"
NON_RESOURCES=src build/selftest "${OUT}" || rc=1

ID=io.github.14cire.non
APP=build/Non.app/Contents/MacOS/Non
LOG="${OUT}/app.log"
: > "${LOG}"
start() {   # start <defaults…>: launch the app and wait until it has settled
    "${APP}" "$@" >> "${LOG}" 2>&1 &
    PID=$!
    settle
}
settle() {  # wait for one more "ready" or "stopped" than before
    for _ in $(seq 1 80); do
        n=$(grep -c -E 'ready:|stopped:' "${LOG}")
        [ "${n}" -gt "${SEEN:-0}" ] && { SEEN=${n}; break; }
        sleep 0.5
    done
    sleep 1.5
    SEEN=$(grep -c -E 'ready:|stopped:' "${LOG}")
    grep -E 'ready:|stopped:|CGError|capture|timing|output' "${LOG}" | tail -"${1:-2}" | sed 's/^.*Non\[[^]]*\] /   /'
}
ax() {      # ax <what for> <script> <arguments…>: AppleScript about our process
    osascript -e 'on run argv' -e 'tell application "System Events" to tell process "Non"' -e "$2" -e 'end tell' -e 'return "ok"' -e 'end run' "${@:3}" 2>&1 | sed "s/^/   $1: /" | cut -c1-160
    sleep 0.5
}
menu() {    # menu <item> [<item in its submenu>]
    ax "menu $*" '
        set bar to menu bar (count of menu bars)
        click menu bar item 1 of bar
        delay 0.4
        set m to menu 1 of menu bar item 1 of bar
        set opener to first menu item of m whose name starts with (item 1 of argv)
        click opener
        if (count of argv) > 1 then
            delay 0.4
            click (first menu item of menu 1 of opener whose name starts with (item 2 of argv))
        end if' "$@"
}
PAGE='window "Non"'
tab() { ax "tab $1" "click radio button (item 1 of argv as integer) of tab group 1 of ${PAGE}" "$1"; }
slide() { ax "slider $1" "set value of (first slider of tab group 1 of ${PAGE} whose description is (item 1 of argv)) to (item 2 of argv as real)" "$1" "$2"; }
press() {   # press <button on the page>
    ax "press $1" "
        repeat with e in (UI elements of ${PAGE}) & (UI elements of tab group 1 of ${PAGE})
            if name of e is (item 1 of argv) then
                perform action \"AXPress\" of e
                return \"ok\"
            end if
        end repeat
        return \"NOT FOUND\"" "$1"
}
popup() {   # popup <which> <item>: choose from a pop-up button in the window
    ax "popup $*" "
        set p to first pop up button of ${PAGE} whose description is (item 1 of argv)
        click p
        delay 0.5
        click (first menu item of menu 1 of p whose name starts with (item 2 of argv))" "$@"
}
shot() { build/shot "${OUT}/$1" | sed 's/^/   /'; }
whole() {   # whole <name>: a picture; the menu bar must span the desktop, or macOS lays things out for another size
    shot "$1" | tee "${OUT}/$1.txt"
    awk '/desk:/ { n++; split($2, s, "x"); if ($0 !~ "menu bar " s[1] " wide") bad = 1 } END { exit bad || n != 1 }' "${OUT}/$1.txt" || { echo "   FAIL: menu bar"; rc=1; }
}
look() {    # look <name> <item whose submenu to open>: picture of the open menu
    ax "look" '
        set bar to menu bar (count of menu bars)
        click menu bar item 1 of bar
        delay 0.4
        click (first menu item of menu 1 of menu bar item 1 of bar whose name starts with (item 1 of argv))' "$2" >/dev/null &
    sleep 2
    shot "$1" >/dev/null
    osascript -e 'tell application "System Events" to key code 53' -e 'delay 0.3' -e 'tell application "System Events" to key code 53' >/dev/null 2>&1
    sleep 0.5
}

echo "== fake PVM"
build/fakepvm 420 > "${OUT}/fakepvm.log" 2>&1 &
FAKE=$!
build/card 700 &
CARD=$!
sleep 5
cat "${OUT}/fakepvm.log"

echo "== 480p, 640×480 desktop, visible range"
defaults delete "${ID}" 2>/dev/null
defaults write "${ID}" family -int 480
start
shot a-full
press 可见边框
slide 可见宽度 92
slide 可见高度 94
slide 左右 5
slide 上下 -4
shot a-frame
press "网格 + 圆"
shot a-grid
press 关
settle
shot a-cut

echo "== the other tabs"
for t in 2 3 4 5 6; do
    tab "${t}"
    [ "${t}" = 3 ] && slide 顶部收窄 4
    [ "${t}" = 4 ] && slide 上下 4
    shot "b-tab${t}" >/dev/null
done
slide 左边留黑 2.0
shot b-black
look b-menu 桌面

echo "== other desktops, with pictures of the PVM during the change"
kill "${CARD}"
slide 左边留黑 0
tab 1; press 还原这一页; settle 1
for d in 800 640 960 1024 640 1280 720 640; do
    popup 桌面 "${d}×" &
    sleep 1
    build/shot "${OUT}/t-${d}" 5 > "${OUT}/t-${d}.txt"
    wait $!
    settle 2
    whole "c-${d}"
done
echo "== started with a larger desktop than the one macOS remembers"
popup 桌面 "800×"
settle 1
kill "${PID}"; sleep 5
defaults write "${ID}" desk.480 1280x960
start
whole c-restarted
build/card 700 &
CARD=$!
popup 信号 "480p 1360"
settle 1
shot d-1360
echo "== app hidden, window closed, opened again"
ax "hide" 'click menu item "隐藏 Non" of menu 1 of menu bar item "Non" of menu bar 1'
shot d-hidden
open build/Non.app
sleep 1
ax "close" "click (first button of ${PAGE} whose subrole is \"AXCloseButton\")"
ax "windows left" 'return (name of windows) as text'
shot d-closed
open build/Non.app
sleep 1.5
ax "windows after opening the app" 'return (name of windows) as text'
shot d-opened

echo "== 720p, straight through, scanlines, patterns without a desktop"
popup 信号 "720p 1280"
settle
menu 扫描线 240
shot e-720
press PLUGE
shot e-pluge
press 钳位
shot e-clamp
press 关
echo "== one click to a desktop"
tab 1
press "改用 960×720 桌面"
settle
slide 可见宽度 95
settle
shot e-cut
echo "== quit from the menu bar"
ax "quit" 'click menu item "退出 Non" of menu 1 of menu bar item "Non" of menu bar 1'
sleep 4
kill -0 "${PID}" 2>/dev/null && { echo "still running"; rc=1; }
shot f-after
kill "${FAKE}" 2>/dev/null
sleep 3

echo "== line timing"
WIRE="${OUT}/wire.edid"
timing() { build/selftest timing "${WIRE}" 1920 480 | sed 's/^/   on the wire: /'; }
export NON_PRETEND_OUTPUT="${WIRE}"
for kind in "" stubborn; do
    cp PVM-D14L5J_v3.bin "${WIRE}"
    build/fakepvm 200 "${WIRE}" ${kind} > "${OUT}/fakepvm${kind}.log" 2>&1 &
    FAKE=$!
    sleep 5
    defaults delete "${ID}" 2>/dev/null
    defaults write "${ID}" family -int 480
    start
    timing
    press 钳位
    tab 6
    slide 同步宽度 1.2
    [ -z "${kind}" ] && shot g-before
    press 应用到侬
    settle 6
    timing
    [ -z "${kind}" ] && shot g-question
    press 保留
    defaults read "${ID}" sync.480 | sed 's/^/   kept: /'
    [ -z "${kind}" ] && shot g-kept
    slide 画面右移 0.4
    press 应用到侬
    settle 6
    timing
    echo "   (no answer)"
    settle 6
    timing
    kill "${PID}"
    sleep 5
    shot "g-quit${kind}"
    echo "   opened again with the kept timing, over the plain EDID"
    cp PVM-D14L5J_v3.bin "${WIRE}"
    sleep 4
    start
    timing
    kill "${PID}"
    sleep 4
    kill "${FAKE}" 2>/dev/null
    sleep 3
    sed 's/^/   /' "${OUT}/fakepvm${kind}.log"
done
unset NON_PRETEND_OUTPUT
kill "${CARD}" 2>/dev/null

echo "== double-clicking pvm-auto.command, then once more after a change"
for i in 1 2; do
    ./pvm-auto.command | sed 's/^/   /'
    sleep 3
    pgrep -fl Non.app/Contents/MacOS/Non | sed 's/^/   /' | grep Applications || { echo "   not running"; rc=1; }
    touch src/app.m
done
./pvm-edid list | sed 's/^/   /'
pkill -x Non
echo "== full log"
cat "${LOG}"
exit ${rc}
