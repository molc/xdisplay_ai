#!/bin/bash
# like run29.sh but pastes the command via clipboard (immune to the Chinese IME eating typed letters)
set -u
NAME="$1"; WAIT="${2:-25}"; SHOT="${3:-after-run}"
export DISPLAY=:29
WID=$(xdotool search --name "172.19.103.29" | head -1); [ -n "$WID" ] || { echo NO_RDP_WINDOW; exit 2; }
xdotool windowfocus --sync "$WID" 2>/dev/null; sleep 0.3
xdotool mousemove 1200 875; xdotool click 1; sleep 0.4
xdotool key --clearmodifiers super+r; sleep 1.5
xdotool key --clearmodifiers ctrl+a; sleep 0.2
printf %s "powershell -NoProfile -ExecutionPolicy Bypass -File \\\\tsclient\\results\\$NAME" | xclip -selection clipboard -i >/dev/null 2>&1; sleep 0.4   # xclip stays resident holding the selection; without the redirect it keeps a non-tty ssh open forever
xdotool key --clearmodifiers ctrl+v; sleep 0.6
mkdir -p /tmp/xdai-s63f/shots; scrot -o /tmp/xdai-s63f/shots/${SHOT}-run-dialog.png
xdotool key --clearmodifiers Return; sleep "$WAIT"
scrot -o /tmp/xdai-s63f/shots/${SHOT}.png; echo "LAUNCHED(paste) $NAME"
