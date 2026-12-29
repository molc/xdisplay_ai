#!/bin/bash
# usage: word-walk.sh <run> <project-name-digits> <outdir>
# Drives the Word-16 GUI walk on .29 (1600x900 RDP on DISPLAY :29) with ops/host/x29.sh and saves numbered screenshots.
# Coordinates measured 2026-11-25 on the r15 client; the client must NOT be running when this starts.
# Gate: word-<run>-save.txt on the share must say SAVED (project json written) — the r15 client failed exactly here.
set -u
RUN="$1"; NAME="$2"; OUT="$3"; H="$(dirname "$0")"; SHARE=/tmp/xdisplay29-rdp-results/xdai
X(){ bash "$H/x29.sh" "$OUT" "$@" >/dev/null; }
mkdir -p "$OUT"; printf '{"run":"%s","name":"%s"}' "$RUN" "$NAME" > "$SHARE/word-walk.json"
cp "$H/../dot29/Word-Walk-Launch-29.ps1" "$SHARE/Word-Walk-Launch-29.ps1.tmp"; printf '\xEF\xBB\xBF' | cat - "$SHARE/Word-Walk-Launch-29.ps1.tmp" > "$SHARE/Word-Walk-Launch-29.ps1"; rm -f "$SHARE/Word-Walk-Launch-29.ps1.tmp"
bash "$H/run29p.sh" 'xdai\Word-Walk-Launch-29.ps1' 30 word-launch >/dev/null
# Xdisplay.exe carries a requireAdministrator manifest: launched by a non-elevated shell it shows UAC on the secure desktop; "是" measured at (698,598)
X shot 00-launch click 698 598 sleep 25
X shot 01-start-screen
X click 725 191 sleep 2 shot 02-new-project-dialog click 685 343 sleep 1 shot 03-item1-resolution-dropdown   # item 1: dropdown lists resolutions
X type 8 key Return sleep 1 click 685 239 type "$NAME" sleep 1 click 1080 517 sleep 8 shot 04-item2-4-5-6-canvas-800x480   # items 2 (window buttons), 4 (键盘页), 5 (first canvas), 6
X click 322 21 sleep 1 shot 05-tools-menu click 333 107 sleep 3 shot 06-item8-image-library click 470 167 sleep 3 shot 07-item8-system-gallery click 1164 58 sleep 1
X click 322 21 sleep 1 click 345 427 sleep 6 shot 08-item12-lua-editor click 1408 100 sleep 2
X click 442 21 sleep 1 shot 09-about-menu click 447 67 sleep 3 shot 10-item14-about-qr click 996 222 sleep 1
X click 442 21 sleep 1 click 447 107 sleep 10 shot 11-item13-help-pdf key Escape sleep 2
# Escape closes Windows' "open with" list. The old click on (1580,20) closed the client instead, so items 15, 16 and the
# minimize shot were pictures of the start page from r48 back (found 2026-12-29).
X click 1419 85 sleep 6 shot 12-item15-ai-workspace move 1548 146 sleep 2 shot 13-item16-tooltip-config move 1578 146 sleep 2 shot 14-item16-tooltip-overview click 1419 85 sleep 2
X key ctrl+s sleep 4 shot 15-after-save
for i in $(seq 1 30); do [ -s "$SHARE/word-$RUN-save.txt" ] && break; sleep 2; done
SAVE=$(cat "$SHARE/word-$RUN-save.txt" 2>/dev/null || echo NO_RESULT); echo "SAVE_GATE $SAVE" | tee "$OUT/save-gate.txt"
X click 1520 20 sleep 2 shot 16-item2-minimized                     # item 2: minimize works
X key super+d sleep 1 shot 17-desktop
echo "WALK_DONE $OUT"; [[ "$SAVE" == SAVED* ]]
