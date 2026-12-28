#!/bin/bash
# Builds the app, checks the arithmetic, then runs the real app against a fake PVM (a virtual
# screen with its ids) and saves pictures of what each display shows.
#   tests/run.sh [output folder]
# Needs the Screen Recording and Accessibility permissions for the terminal it runs in.
cd "$(dirname "$0")/.." || exit 1
OUT="${1:-build/test}"
mkdir -p "${OUT}" build
rc=0

./build.sh || exit 1
FW="-framework Cocoa -framework Metal -framework QuartzCore -framework ScreenCaptureKit -framework CoreMedia -framework CoreVideo"
xcrun clang -fobjc-arc -Wall ${FW} -o build/selftest tests/selftest.m src/layout.m src/picture.m || exit 1
xcrun clang -fobjc-arc -Wall ${FW} -o build/fakepvm tests/fakepvm.m || exit 1
xcrun clang -fobjc-arc -Wall ${FW} -o build/shot tests/shot.m || exit 1

echo "== arithmetic and shader"
NON_RESOURCES=src build/selftest "${OUT}" || rc=1

APP=build/Non.app/Contents/MacOS/Non
LOG="${OUT}/app.log"
start() {   # start <defaults…>: launch the app and wait until it has settled
    : > "${LOG}"
    "${APP}" "$@" >> "${LOG}" 2>&1 &
    PID=$!
    settle
}
settle() {  # wait for one more "ready" or "stopped" than before
    for _ in $(seq 1 60); do
        n=$(grep -c -E 'ready:|stopped:' "${LOG}")
        [ "${n}" -gt "${SEEN:-0}" ] && { SEEN=${n}; break; }
        sleep 0.5
    done
    sleep 1.5
    grep -E 'ready:|stopped:|CGError|capture' "${LOG}" | tail -3 | sed 's/^.*Non\[[^]]*\] /   /'
}
menu() {    # menu <item> [<item in its submenu>]
    osascript - "$@" <<'AS' 2>&1 | sed 's/^/   menu: /'
on run argv
    tell application "System Events" to tell process "Non"
        set bar to menu bar (count of menu bars)
        click menu bar item 1 of bar
        delay 0.4
        set m to menu 1 of menu bar item 1 of bar
        if (count of argv) is 1 then
            click (first menu item of m whose name starts with (item 1 of argv))
        else
            set opener to first menu item of m whose name starts with (item 1 of argv)
            click opener
            delay 0.4
            click (first menu item of menu 1 of opener whose name starts with (item 2 of argv))
        end if
    end tell
    return "ok"
end run
AS
    sleep 0.5
}
shot() { build/shot "${OUT}/$1" | sed 's/^/   /'; }
look() {    # look <name> [<item whose submenu to open>]: picture of the open menu
    osascript - "${@:2}" <<'AS' >/dev/null 2>&1 &
on run argv
    tell application "System Events" to tell process "Non"
        set bar to menu bar (count of menu bars)
        click menu bar item 1 of bar
        delay 0.4
        if (count of argv) > 0 then click (first menu item of menu 1 of menu bar item 1 of bar whose name starts with (item 1 of argv))
    end tell
end run
AS
    sleep 2
    shot "$1" >/dev/null
    osascript -e 'tell application "System Events" to key code 53' -e 'delay 0.3' -e 'tell application "System Events" to key code 53' >/dev/null 2>&1
    sleep 0.5
}

echo "== fake PVM"
build/fakepvm 420 > "${OUT}/fakepvm.log" 2>&1 &
FAKE=$!
sleep 5
cat "${OUT}/fakepvm.log"

echo "== 480p, 640×480 desktop"
SEEN=0; start -family 480 -desk.480 640x480 -signal.480 auto
menu 测试图 网格
sleep 2
shot a-640

echo "== menu and panel"
look b-menu 桌面
look b-signal 信号
menu 画面调节
sleep 1
shot b-panel
for t in 2 3 4; do
    osascript -e 'on run argv' -e 'tell application "System Events" to tell process "Non" to click radio button ((item 1 of argv) as integer) of tab group 1 of window "侬：画面调节"' -e 'end run' "${t}" 2>&1 | sed 's/^/   tab: /' | cut -c1-120
    sleep 0.5
    shot "b-tab${t}" >/dev/null
    # Move the first slider: narrower top on page 2, red down in the corner on page 3.
    [ "${t}" -lt 4 ] && osascript -e 'on run argv' -e 'tell application "System Events" to tell process "Non" to set value of slider 1 of tab group 1 of window "侬：画面调节" to ((item 1 of argv) as real)' -e 'end run' "$((12 - 4 * (t - 1)))" 2>&1 | sed 's/^/   slider: /'
    sleep 0.5
    shot "b-moved${t}" >/dev/null
done

echo "== other desktops, chosen in the menu"
kill "${PID}"; sleep 3
defaults delete io.github.14cire.non 2>/dev/null
defaults write io.github.14cire.non family -int 480
SEEN=0; start
for d in 854 800 720 1280 640; do
    menu 桌面 "${d}×"
    settle
    menu 测试图 网格
    sleep 1.5
    shot "c-${d}"
done
menu 信号 "480p　1360"
settle
shot d-1360
echo "== 720p, straight through, scanlines"
menu 信号 "720p　1280"
settle
menu 扫描线 240
menu 测试图 PLUGE
sleep 1.5
shot e-720
echo "== quit"
menu 退出
sleep 4
kill -0 "${PID}" 2>/dev/null && { echo "still running"; rc=1; }
build/shot "${OUT}/f-after" | sed 's/^/   /'
echo "== double-clicking pvm-auto.command"
touch src/app.m
./pvm-auto.command | sed 's/^/   /'
sleep 3
if pgrep -xl Non | sed 's/^/   /' | grep Non; then pkill -x Non; else echo "   not running"; rc=1; fi
kill "${FAKE}" 2>/dev/null
echo "== full log"
cat "${LOG}"
exit ${rc}
