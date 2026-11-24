#!/bin/bash
# tiny xdotool driver for the .29 RDP window on DISPLAY :29 (1600x900)
# usage: x29.sh <shotdir> cmd [args] ; cmd ...   (commands separated by ';' tokens)
#   focus | click X Y | dclick X Y | rclick X Y | move X Y | key KEYS | type TEXT | sleep S | shot NAME | wheel up|down N
export DISPLAY=:29
OUT="$1"; shift; mkdir -p "$OUT"
WID=$(xdotool search --name "172.19.103.29" | head -1)
focus(){ xdotool windowactivate --sync "$WID" 2>/dev/null; xdotool windowfocus --sync "$WID" 2>/dev/null; sleep 0.2; }
focus
args=("$@"); i=0; n=${#args[@]}
while [ $i -lt $n ]; do
  c=${args[$i]}; i=$((i+1))
  case "$c" in
    focus) focus;;
    click) xdotool mousemove "${args[$i]}" "${args[$((i+1))]}"; sleep 0.15; xdotool click 1; i=$((i+2)); sleep 0.6;;
    dclick) xdotool mousemove "${args[$i]}" "${args[$((i+1))]}"; sleep 0.15; xdotool click --repeat 2 --delay 80 1; i=$((i+2)); sleep 0.6;;
    rclick) xdotool mousemove "${args[$i]}" "${args[$((i+1))]}"; sleep 0.15; xdotool click 3; i=$((i+2)); sleep 0.6;;
    move) xdotool mousemove "${args[$i]}" "${args[$((i+1))]}"; i=$((i+2)); sleep 0.5;;
    drag) xdotool mousemove "${args[$i]}" "${args[$((i+1))]}"; sleep 0.2; xdotool mousedown 1; sleep 0.2; xdotool mousemove_relative 10 10; sleep 0.2; xdotool mousemove "${args[$((i+2))]}" "${args[$((i+3))]}"; sleep 0.3; xdotool mouseup 1; i=$((i+4)); sleep 0.6;;
    key) xdotool key --clearmodifiers "${args[$i]}"; i=$((i+1)); sleep 0.5;;
    type) xdotool type --delay 20 --clearmodifiers "${args[$i]}"; i=$((i+1)); sleep 0.3;;
    sleep) sleep "${args[$i]}"; i=$((i+1));;
    shot) scrot -o "$OUT/${args[$i]}.png"; i=$((i+1));;
    wheel) b=4; [ "${args[$i]}" = "down" ] && b=5; xdotool click --repeat "${args[$((i+1))]}" --delay 60 $b; i=$((i+2)); sleep 0.4;;
    ';') ;;
    *) echo "unknown cmd $c" >&2;;
  esac
done
ls "$OUT" | tail -3
