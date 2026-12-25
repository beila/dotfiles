#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
XMONAD_DIR="$ROOT/xwindow/xmonad.symlink"
XMONAD_WRAPPER=$(command -v xmonad || true)
XMONAD_GHC=
if [[ -n "$XMONAD_WRAPPER" ]]; then
    XMONAD_GHC=$(sed -n "s/^export XMONAD_GHC='\\(.*\\)'/\\1/p" "$XMONAD_WRAPPER")
fi
XMONAD_GHC=${XMONAD_GHC:-ghc}
BUILD_DIR=$(mktemp -d /tmp/xmonad-dock-test.XXXXXX)
DISPLAY_NUMBER=

cleanup() {
    for pid in "${GHOSTTY_PID:-}" "${LOCK_SCREEN_PID:-}" "${OSD_PID:-}" "${ZOOM_JOIN_PID:-}" "${ZOOM_REMINDER_PID:-}" "${ZOOM_ANCHOR_PID:-}" "${FIREFOX_PID:-}" "${NORMAL_PID:-}" "${CLIENT_PID:-}" "${DOCK_PID:-}" "${XMONAD_PID:-}" "${XEPHYR_PID:-}"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" 2>/dev/null || true
        fi
    done
    rm -rf "$BUILD_DIR"
}
trap cleanup EXIT

for candidate in $(seq 90 110); do
    if [[ ! -e /tmp/.X"$candidate"-lock &&
          ! -S /tmp/.X11-unix/X"$candidate" ]] &&
        ! xdpyinfo -display ":$candidate" >/dev/null 2>&1; then
        DISPLAY_NUMBER=$candidate
        break
    fi
done
[[ -n "$DISPLAY_NUMBER" ]] || {
    echo "FAIL: no free nested X display"
    exit 1
}

cd "$XMONAD_DIR"
"$XMONAD_GHC" \
    --make \
    xmonad.hs \
    test/XMonadDockConfig.hs \
    -i. \
    -ilib \
    -main-is XMonadDockConfig.main \
    -fforce-recomp \
    -outputdir "$BUILD_DIR/config-objects" \
    -o "$BUILD_DIR/xmonad-dock-config"
"$XMONAD_GHC" \
    --make \
    test/XMonadDockWindow.hs \
    -main-is XMonadDockWindow.main \
    -fforce-recomp \
    -outputdir "$BUILD_DIR/dock-objects" \
    -o "$BUILD_DIR/xmonad-dock-window"
"$XMONAD_GHC" \
    --make \
    test/XMonadTestClient.hs \
    -main-is XMonadTestClient.main \
    -fforce-recomp \
    -outputdir "$BUILD_DIR/client-objects" \
    -o "$BUILD_DIR/xmonad-test-client"

mkdir -p "$BUILD_DIR/config" "$BUILD_DIR/data" "$BUILD_DIR/cache"
Xephyr ":$DISPLAY_NUMBER" -screen 1000x700 -nolisten tcp -noreset >/dev/null 2>&1 &
XEPHYR_PID=$!
for _ in $(seq 1 50); do
    xdpyinfo -display ":$DISPLAY_NUMBER" >/dev/null 2>&1 && break
    sleep 0.1
done
xdpyinfo -display ":$DISPLAY_NUMBER" >/dev/null

export DISPLAY=":$DISPLAY_NUMBER"
export XMONAD_CONFIG_DIR="$BUILD_DIR/config"
export XMONAD_DATA_DIR="$BUILD_DIR/data"
export XMONAD_CACHE_DIR="$BUILD_DIR/cache"

"$BUILD_DIR/xmonad-dock-config" >/dev/null 2>&1 &
XMONAD_PID=$!
"$BUILD_DIR/xmonad-dock-window" >/dev/null 2>&1 &
DOCK_PID=$!
xmessage -name xmonad-dock-test-client -buttons "" "dock strut regression" >/dev/null 2>&1 &
CLIENT_PID=$!

CLIENT_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-dock-test-client | head -1)
DOCK_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-dock-test-panel | head -1)

wait_until_tiled() {
    local geometry
    local width
    local height
    for _ in $(seq 1 50); do
        geometry=$(xdotool getwindowgeometry --shell "$CLIENT_WINDOW")
        width=$(sed -n 's/^WIDTH=//p' <<<"$geometry")
        height=$(sed -n 's/^HEIGHT=//p' <<<"$geometry")
        if ((width >= 900 && height >= 600)); then
            return
        fi
        sleep 0.1
    done
    echo "FAIL: client was not tiled before geometry assertions"
    exit 1
}

assert_avoids_panel() {
    local stage=$1
    local geometry
    local y
    local height
    geometry=$(xdotool getwindowgeometry --shell "$CLIENT_WINDOW")
    y=$(sed -n 's/^Y=//p' <<<"$geometry")
    height=$(sed -n 's/^HEIGHT=//p' <<<"$geometry")
    if ((y + height > 652)); then
        echo "FAIL: $stage client overlaps 48px dock: y=$y height=$height"
        exit 1
    fi
}

wait_until_tiled
assert_avoids_panel "initial layout"
xdotool key super+b
sleep 0.2
assert_avoids_panel "after Super+B"

xdotool key super+shift+b
sleep 0.2
geometry=$(xdotool getwindowgeometry --shell "$CLIENT_WINDOW")
y=$(sed -n 's/^Y=//p' <<<"$geometry")
height=$(sed -n 's/^HEIGHT=//p' <<<"$geometry")
if ((y + height <= 652)); then
    echo "FAIL: test-only ToggleStruts did not hide the dock gap"
    exit 1
fi

kill "$XMONAD_PID"
wait "$XMONAD_PID" 2>/dev/null || true
"$BUILD_DIR/xmonad-dock-config" >/dev/null 2>&1 &
XMONAD_PID=$!
sleep 0.5
assert_avoids_panel "after restart"

"$BUILD_DIR/xmonad-test-client" com.mitchellh.ghostty "[cvim] ~/src/nvim" &
GHOSTTY_PID=$!
GHOSTTY_WINDOW=$(timeout 10 xdotool search --sync --class '^com\.mitchellh\.ghostty$' | head -1)
tag_search=(xdotool search --onlyvisible --classname)
tag_name='^xmonad-window-tag$'
set_ghostty_title() {
    xprop -id "$GHOSTTY_WINDOW" -f _NET_WM_NAME 8u -set _NET_WM_NAME "$1"
    xprop -id "$GHOSTTY_WINDOW" -f WM_NAME 8s -set WM_NAME "$1"
}
timeout 5 "${tag_search[@]}" --sync "$tag_name" >/dev/null
set_ghostty_title "[cvim] ~ · nvim"
for _ in $(seq 1 50); do
    "${tag_search[@]}" "$tag_name" >/dev/null || break
    sleep 0.05
done
if "${tag_search[@]}" "$tag_name" >/dev/null; then
    echo "FAIL: the Ghostty tag covers the Neovim tab line"
    exit 1
fi
set_ghostty_title "[cvim] ~/src/nvim"
GHOSTTY_TAG=$(timeout 5 "${tag_search[@]}" --sync "$tag_name")

tag_pixels() {
    xwd -silent -id "$GHOSTTY_TAG" | cksum
}

wait_for_tag_repaint() {
    local previous_pixels=$1
    local pixels
    for _ in $(seq 1 50); do
        pixels=$(tag_pixels) || return 1
        if [[ "$pixels" != "$previous_pixels" ]]; then
            printf '%s\n' "$pixels"
            return
        fi
        sleep 0.05
    done
    return 1
}

sleep 0.2
prompt_pixels=$(tag_pixels)
set_ghostty_title "[cvim] 한글"
hangul_pixels=$(wait_for_tag_repaint "$prompt_pixels") || {
    echo "FAIL: the Ghostty tag did not render the new title"
    exit 1
}
set_ghostty_title "[cvim] 글한"
wait_for_tag_repaint "$hangul_pixels" >/dev/null || {
    echo "FAIL: the Ghostty tag renders different Hangul as the same glyphs"
    exit 1
}

kill "$GHOSTTY_PID"
wait "$GHOSTTY_PID" 2>/dev/null || true
GHOSTTY_PID=

"$BUILD_DIR/xmonad-test-client" normal xmonad-normal-test >/dev/null 2>&1 &
NORMAL_PID=$!
"$BUILD_DIR/xmonad-test-client" firefox xmonad-firefox-test >/dev/null 2>&1 &
FIREFOX_PID=$!
NORMAL_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-normal-test | head -1)
FIREFOX_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-firefox-test | head -1)

stack_index() {
    local window_id=$1
    local hex_id
    hex_id=$(printf '0x%x' "$window_id")
    xwininfo -root -children |
        awk -v target="$hex_id" 'tolower($1) == tolower(target) { print NR; exit }'
}

assert_above() {
    local upper=$1
    local lower=$2
    local stage=$3
    local upper_index
    local lower_index
    for _ in $(seq 1 50); do
        upper_index=$(stack_index "$upper")
        lower_index=$(stack_index "$lower")
        if [[ -n "$upper_index" && -n "$lower_index" && "$upper_index" -lt "$lower_index" ]]; then
            return
        fi
        sleep 0.1
    done
    echo "FAIL: $stage stacking order is incorrect: upper=$upper_index lower=$lower_index"
    exit 1
}

assert_focused() {
    local expected=$1
    local stage=$2
    local focused
    focused=$(xdotool getwindowfocus)
    if [[ "$focused" != "$expected" ]]; then
        echo "FAIL: $stage did not receive focus"
        exit 1
    fi
}

xdotool mousemove --window "$FIREFOX_WINDOW" 20 20
sleep 0.2
assert_focused "$FIREFOX_WINDOW" "Firefox setup client"

xdotool windowraise "$DOCK_WINDOW"
xdotool mousemove --window "$NORMAL_WINDOW" 20 20
sleep 0.2
assert_focused "$NORMAL_WINDOW" "normal client"
assert_above "$NORMAL_WINDOW" "$DOCK_WINDOW" "normal focused client"

xdotool windowraise "$DOCK_WINDOW"
xdotool mousemove --window "$FIREFOX_WINDOW" 20 20
sleep 0.2
assert_focused "$FIREFOX_WINDOW" "Firefox client"
assert_above "$DOCK_WINDOW" "$FIREFOX_WINDOW" "Firefox exclusion"

xdotool mousemove --window "$NORMAL_WINDOW" 20 20
sleep 0.2
assert_focused "$NORMAL_WINDOW" "client to move to the meeting workspace"
xdotool key super+shift+8
xdotool key super+8
sleep 0.2
"$BUILD_DIR/xmonad-test-client" normal xmonad-zoom-focus-anchor >/dev/null 2>&1 &
ZOOM_ANCHOR_PID=$!
ZOOM_ANCHOR_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-zoom-focus-anchor | head -1)
assert_focused "$ZOOM_ANCHOR_WINDOW" "Zoom focus anchor"

"$BUILD_DIR/xmonad-test-client" zoom zoom_linux_float_message_reminder >/dev/null 2>&1 &
ZOOM_REMINDER_PID=$!
timeout 10 xdotool search --sync --name zoom_linux_float_message_reminder >/dev/null
sleep 0.2
assert_focused "$ZOOM_ANCHOR_WINDOW" "Zoom reminder focus preservation"

"$BUILD_DIR/xmonad-test-client" zoom "Zoom Workplace" >/dev/null 2>&1 &
ZOOM_JOIN_PID=$!
ZOOM_JOIN_WINDOW=$(timeout 10 xdotool search --sync --name "Zoom Workplace" | head -1)
sleep 0.2
assert_focused "$ZOOM_JOIN_WINDOW" "pre-signature Zoom join popup"
xprop -id "$ZOOM_JOIN_WINDOW" \
    -f _NET_WM_STATE 32a \
    -set _NET_WM_STATE _NET_WM_STATE_ABOVE
sleep 0.2
assert_focused "$ZOOM_ANCHOR_WINDOW" "late-signature Zoom join popup"

"$BUILD_DIR/xmonad-test-client" \
    --override zoom-osd osd xmonad-osd-test >/dev/null 2>&1 &
OSD_PID=$!
OSD_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-osd-test | head -1)
"$BUILD_DIR/xmonad-test-client" \
    --override lock-screen lock-screen xmonad-lock-screen-test >/dev/null 2>&1 &
LOCK_SCREEN_PID=$!
LOCK_SCREEN_WINDOW=$(timeout 10 xdotool search --sync --name xmonad-lock-screen-test | head -1)
assert_above "$LOCK_SCREEN_WINDOW" "$OSD_WINDOW" "initial lock-screen test"

xdotool key super+shift+o
assert_above "$OSD_WINDOW" "$LOCK_SCREEN_WINDOW" "generic OSD identity"
xdotool windowraise "$LOCK_SCREEN_WINDOW"

xprop -root \
    -f _XMONAD_SCREEN_LOCKED 32c \
    -set _XMONAD_SCREEN_LOCKED 1
sleep 0.2
assert_above "$OSD_WINDOW" "$LOCK_SCREEN_WINDOW" "lock-state generic OSD raise"

xdotool windowraise "$LOCK_SCREEN_WINDOW"
assert_above "$LOCK_SCREEN_WINDOW" "$OSD_WINDOW" "lock-screen remap setup"
xdotool windowunmap "$LOCK_SCREEN_WINDOW"
xdotool windowmap --sync "$LOCK_SCREEN_WINDOW"
sleep 0.2
assert_above "$OSD_WINDOW" "$LOCK_SCREEN_WINDOW" "locked MapNotify generic OSD raise"

xdotool mousemove --window "$NORMAL_WINDOW" 20 20
sleep 0.2
assert_focused "$NORMAL_WINDOW" "focus change behind the lock screen"
assert_above "$LOCK_SCREEN_WINDOW" "$NORMAL_WINDOW" "lock screen above the focused client"
assert_above "$LOCK_SCREEN_WINDOW" "$ZOOM_JOIN_WINDOW" "lock screen above the floating client"

xprop -root -f _XMONAD_SCREEN_LOCKED 32c -set _XMONAD_SCREEN_LOCKED 0
xdotool mousemove --window "$ZOOM_ANCHOR_WINDOW" 20 20
sleep 0.2
xdotool mousemove --window "$NORMAL_WINDOW" 20 20
sleep 0.2
assert_focused "$NORMAL_WINDOW" "focus change after unlock"
assert_above "$NORMAL_WINDOW" "$LOCK_SCREEN_WINDOW" "focus raise after unlock"

echo "PASS: dock, Ghostty title tags, focus restacking, Zoom focus, and lock-screen OSD rules"
