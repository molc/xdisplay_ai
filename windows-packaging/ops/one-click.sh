#!/bin/bash
# 一键打包（控制端 Mac 上运行）。阶段标记写在 ~/.xdai-oneclick/<run>/，中断后重跑同一条命令从断点继续。
#   ops/one-click.sh client  <tag> <source.tar.gz>                      在 builder 上编 Xdisplay.exe，放进 inputs，打印 SHA/bytes
#   ops/one-click.sh package <run> --prev <rN> [--base <commit>] [--reason "..."] [--baseline <id>] [--no-word] [--deliver-only]
#   ops/one-click.sh backend <rev>                                       换后端：做快照→传到 builder 换掉 inputs\backend\source（旧的备份到 T:\backup）→ 改钉（版本、标签、prompt 合同）
#   ops/one-click.sh backend-update <rev>                                只做热更新包 ~/Downloads/XDisplayAI-backend-<rev>.zip（装好的机器上 Update-BackendSource.ps1 -SourcePath <zip>）
#       --baseline <id>: 场景二先装哪个包再升级。013（默认）= 客户的 0.1.3；其它 = .29 上 pkg-<id> 里的 0.1.4 包
#                        （id 是以前的 run，如 r15，或 s63f = 2026-11-11 交付的 r12），其 SHA 取自宿主机 /dev/shm/xdai-deliver-<id> 或 xdai-pkg-<id>
set -euo pipefail
HOST=root@172.19.103.18; VM=win11-wsl2-builder; OPS=/dev/shm/xdai-ops; SHARE=/tmp/xdisplay29-rdp-results/xdai; HOSTDIR=/tmp/xdai-s63f
REPO="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)/windows-packaging"; cd "$REPO"
h(){ ssh -n -o BatchMode=yes -o ServerAliveInterval=30 "$HOST" "$@"; }   # -n: never hand our stdin to a remote command (a detached server there held ssh open for 47 min)
qga(){ local f="$1" r="/tmp/oc-$(basename "$1")"; scp -q "$f" "$HOST:$r"; h "python3 $OPS/host/qga.py $VM $r" | tr -d '\r' | grep -v '^GUEST_EXEC_PID\|^out-data MARK\|^GUEST_EXIT\|^$' || true; }
qgac(){ local f; f=$(mktemp -t oc).ps1; printf '"MARK oc"\n%s\n' "$1" > "$f"; qga "$f"; rm -f "$f"; }
mark(){ touch "$STATE/$1"; }; done_(){ [ -e "$STATE/$1" ]; }
phase(){ local n="$1"; shift; if done_ "$n"; then echo "[skip] $n"; return 0; fi; echo "== $n $(date '+%m-%d %H:%M')"; "$@"; mark "$n"; }
wait_share(){ # wait_share <file> <regex-of-success> <seconds> ; prints the file, fails on timeout
  local f="$SHARE/$1" re="$2" t="$3" i; for ((i=0;i<t;i+=20)); do if h "test -s $f" && h "grep -q '$re' $f"; then h "cat $f"; return 0; fi; if h "test -s $f" && h "grep -q 'FAIL\|ERROR' $f"; then h "cat $f"; return 1; fi; sleep 20; done; echo "TIMEOUT waiting $1"; return 1; }
sync_ops(){ h "mkdir -p $OPS $(dirname $OPS)/manifests/pins"; scp -q -r ops/host ops/builder ops/dot29 "$HOST:$OPS/"; scp -q manifests/pins/offline-inputs.s63f.json "$HOST:$(dirname $OPS)/manifests/pins/"; scp -q manifests/bundle.json "$HOST:$(dirname $OPS)/manifests/"; h "chmod +x $OPS/host/*.sh"; }   # render-run.py reads the pins two levels above ops/host
free_port(){ # free_port <from> : first free TCP port on the host at or above <from>
  h "p=$1; while ss -ltn | grep -q \":\$p \"; do p=\$((p+1)); done; echo \$p"; }
overlay_root(){ h 'for p in $(ss -ltnp | grep ":18049 " | grep -o "pid=[0-9]*" | cut -d= -f2); do readlink /proc/$p/cwd; break; done' ; }

cmd_client(){ # client <tag> <tar.gz>
  local TAG="$1" TAR="$2" SHA ROOT; SHA=$(shasum -a 256 "$TAR" | cut -c1-64 | tr a-f A-F); STATE=~/.xdai-oneclick/client-$TAG; mkdir -p "$STATE"
  phase sync_ops sync_ops; ROOT=$(overlay_root); [ -n "$ROOT" ] || { echo "no overlay server on 18049"; exit 2; }
  upload(){ h "mkdir -p $ROOT/client$TAG"; scp -q "$TAR" "$HOST:$ROOT/client$TAG/source.tar.gz"; }; phase upload upload
  build(){ sed -e "s/__TAG__/$TAG/g; s/__SHA__/$SHA/g" ops/builder/Build-Client.ps1.tmpl > "$STATE/build.ps1"; scp -q "$STATE/build.ps1" "$HOST:$ROOT/client$TAG/build-client.ps1"
    qgac "& curl.exe --noproxy '*' -fsL -o 'T:\logs\build-client$TAG.ps1' 'http://172.19.103.18:18049/client$TAG/build-client.ps1'; Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File T:\logs\build-client$TAG.ps1'; 'kicked'"; }; phase build build
  poll(){ local out; while :; do out=$(qgac "Get-Content 'T:\logs\client$TAG-build-status.txt' -ErrorAction SilentlyContinue"); echo "$out" | tail -2; local last; last=$(echo "$out" | grep -E '^[0-9]{4}-' | sort | tail -1 || true)   # only the newest status line counts: concurrent qga calls can splice another file's old lines into $out (a 2026-11-24 'FAIL' stopped the 12-08 run)
    echo "$last" | grep -q ' DONE' && break; echo "$last" | grep -q ' FAIL' && { qgac "Get-Content 'T:\logs\client$TAG-build.out' -Tail 30"; return 1; }; sleep 180; done; echo "$out" > "$STATE/status.txt"; }; phase poll poll
  install(){ qgac "Copy-Item 'T:\work\client$TAG-compiled\Xdisplay.exe' 'T:\source-e2e27dd8\windows-packaging\inputs\client\xdisplay-win64\Xdisplay.exe' -Force; \$e=Get-Item 'T:\source-e2e27dd8\windows-packaging\inputs\client\xdisplay-win64\Xdisplay.exe'; 'INPUTS_CLIENT bytes='+\$e.Length+' sha256='+(Get-FileHash \$e.FullName).Hash" | tee "$STATE/inputs.txt"; }; phase install install
  cat "$STATE/inputs.txt"; echo "next: ops/host/pin-client.py --sha <sha> --bytes <bytes> --git-tip $TAG --note '...' && git commit, then ops/one-click.sh package rN --prev ..."; }

cmd_package(){
  local RUN="$1"; shift; local PREV='' BASE='' REASON="$RUN" BASELINE=013 WORD=1 DELIVER_ONLY=0
  while [ $# -gt 0 ]; do case "$1" in --prev) PREV="$2"; shift 2;; --base) BASE="$2"; shift 2;; --reason) REASON="$2"; shift 2;; --baseline) BASELINE="$2"; shift 2;; --no-word) WORD=0; shift;; --deliver-only) DELIVER_ONLY=1; shift;; *) echo "unknown $1"; exit 2;; esac; done
  [[ "$RUN" =~ ^r[0-9]+$ ]] || { echo "run must look like r16"; exit 2; }; [ -n "$PREV" ] || { echo "--prev <rN> required"; exit 2; }
  local N=${RUN#r} RUNU; RUNU=$(echo "$RUN" | tr a-z A-Z); local PKG=/dev/shm/xdai-pkg-$RUN PORT_PKG=$((18100+N)) PORT_RECV=$((27100+N)) HEAD; HEAD=$(git rev-parse HEAD)
  STATE=~/.xdai-oneclick/$RUN; mkdir -p "$STATE"; echo "run=$RUN prev=$PREV head=$HEAD baseline=$BASELINE"
  [ -z "$(git status --porcelain -- . ':!acceptance' ':!ops' | grep -v '^??')" ] || { echo "windows-packaging has uncommitted tracked changes; commit first (overlay copies the working tree)"; exit 2; }
  phase sync_ops sync_ops
  local ROOT; ROOT=$(overlay_root); [ -n "$ROOT" ] || { ROOT=/dev/shm/xdai-overlay; h "mkdir -p $ROOT && cd $ROOT && setsid -f nohup python3 -m http.server 18049 --bind 172.19.103.18 >/dev/null 2>&1 </dev/null"; sleep 1; }
  if [ -z "$BASE" ]; then BASE=$(qgac "(Get-Content 'T:\logs\\$PREV-state.json' -Raw | ConvertFrom-Json).sourceCommit" | tr -d '\r' | grep -E '^[0-9a-f]{40}$' | head -1 || true); fi; [ -n "$BASE" ] || { echo "cannot read builder base commit from $PREV-state.json; pass --base"; exit 2; }; echo "builder tree = $BASE"
  overlay(){ ops/host/stage-overlay.sh "$RUN" "$BASE" "$STATE/overlay-files"; h "rm -rf $ROOT/$RUN"; scp -q -r "$STATE/overlay-files/$RUN" "$HOST:$ROOT/$RUN"; h "cp $OPS/builder/*.ps1 $ROOT/"; }
  build(){ qgac "\$b='http://172.19.103.18:18049'; foreach(\$n in 'Sync-SourceOverlay.ps1','Invoke-NativeBuild.ps1','Get-BuildPhase.ps1','Invoke-DeltaUpload.ps1','Invoke-VerifyPass.ps1','Upload-DistMeta.ps1'){ Invoke-WebRequest -UseBasicParsing \"\$b/\$n\" -OutFile \"T:\logs\\\$n\" }
Start-Process powershell -WindowStyle Hidden -ArgumentList \"-NoProfile -ExecutionPolicy Bypass -File T:\logs\Sync-SourceOverlay.ps1 -Run $RUN -BaseUrl \$b/$RUN\"; Start-Sleep 15
Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File T:\logs\Invoke-NativeBuild.ps1 -Run $RUN -SourceCommit $HEAD -Reason \"$REASON\"'; 'kicked'"
    local out; while :; do sleep 240; out=$(qgac "& T:\logs\Get-BuildPhase.ps1 -Run $RUN" | grep PHASE || true); echo "$(date +%H:%M) $out"; echo "$out" | grep -q 'NATIVE_EXIT0_ACCEPTANCE_PENDING' && break; echo "$out" | grep -q 'STOPPED\|exit=[1-9]' && { qgac "Get-Content 'T:\logs\\$RUN-state.json' -Raw"; qgac "Get-Content 'T:\logs\\$RUN-unit-tests.log' -Tail 20"; return 1; }; done; }
  upload(){ h "mkdir -p $PKG && cp -al /dev/shm/xdai-pkg-$PREV/. $PKG/ 2>/dev/null"   # keep NOT_READY.txt: the delta upload skips it when identical to --prev (recv.py replaces by rename, so hard links are safe)
    # a receiver left over from an older run may already own the planned port and would swallow the upload into its own dir (r16, 2026-11-25): always start ours on a free port
    PORT_RECV=$(free_port $PORT_RECV); echo "$PORT_RECV" > "$STATE/recv.port"; h "cd /dev/shm && setsid -f nohup python3 -I $OPS/host/recv.py $PORT_RECV $PKG >/dev/shm/recv-$RUN.log 2>&1 </dev/null; sleep 1; ss -ltn | grep -q ':$PORT_RECV ' && echo RECV_UP"   # setsid -f: never leave the remote bash waiting on a background child
    qgac "Remove-Item 'T:\logs\upload-$RUN-progress.txt' -Force -ErrorAction SilentlyContinue; & T:\logs\Invoke-DeltaUpload.ps1 -Run $RUN -PreviousRun $PREV -ReceiverUrl http://172.19.103.18:$PORT_RECV/"   # a stale DONE from an earlier attempt would end the wait immediately
    local last; while :; do sleep 30; last=$(qgac "Get-Content 'T:\logs\upload-$RUN-progress.txt' -Tail 1" | tr -d '\r' | tail -1); echo "$last"; [[ "$last" == DONE* ]] && break; [[ "$last" == ERROR* ]] && return 1; done
    # the package dir is hard-link seeded from --prev: drop every file this run's manifest does not list (e.g. Docker/WSL
    # installers and old cabs when r17 went native), otherwise they would ride along into the delivery
    h "cd $PKG && rm -f *.partial && python3 -c 'import json,os;keep={e[\"relativePath\"] for e in json.load(open(\"artifacts-dev.json\",encoding=\"utf-8-sig\"))}|{\"artifacts-dev.json\"};[(print(\"removed stale\",f),os.remove(f)) for f in sorted(os.listdir(\".\")) if os.path.isfile(f) and f not in keep]'"
    h "python3 -I $OPS/host/verify-dist.py $PKG | grep -v '^OK'" | tee "$STATE/verify-dist.txt"; ! grep -q "EXTRA_NOT_IN_MANIFEST \[.\+\]" "$STATE/verify-dist.txt" && ! grep '^BAD ' "$STATE/verify-dist.txt" | grep -qv NOT_READY.txt   # NOT_READY.txt legitimately differs until the release gate
    PORT_PKG=$(free_port $PORT_PKG); echo "$PORT_PKG" > "$STATE/pkg.port"; h "cd $PKG && setsid -f nohup python3 -m http.server $PORT_PKG --bind 172.19.103.18 >/dev/null 2>&1 </dev/null; true"
    sleep 2; h "sha256sum $PKG/XDisplayAI-0.1.4-dev.exe" | cut -c1-64 > "$STATE/bundle.sha"; [ "$(wc -c < "$STATE/bundle.sha" | tr -d ' ')" = 65 ] || { echo "no bundle sha"; return 1; }; echo "bundle sha $(cat "$STATE/bundle.sha")"; }
  render(){ PORT_PKG=$(cat "$STATE/pkg.port"); local args=(); if [ "$BASELINE" != 013 ]; then local bsha; bsha=$(h "sha256sum /dev/shm/xdai-deliver-$BASELINE/XDisplayAI-0.1.4-dev.exe 2>/dev/null || sha256sum /dev/shm/xdai-pkg-$BASELINE/XDisplayAI-0.1.4-dev.exe" | cut -c1-64); [ ${#bsha} -eq 64 ] || { echo "no baseline package for $BASELINE on host"; return 1; }
      args=(--baseline-exe "C:\\Users\\Public\\XDisplayAI-014-candidate\\pkg-$BASELINE\\XDisplayAI-0.1.4-dev.exe" --baseline-sha "$bsha" --baseline-version 0.1.4 --baseline-tag "$BASELINE" --baseline-desc "0.1.4 $BASELINE (previously delivered package)"); fi
    local qargs=''; [ ${#args[@]} -gt 0 ] && qargs=$(printf '%q ' "${args[@]}")
    h "python3 $OPS/host/render-run.py --run $RUN --bundle-sha $(cat "$STATE/bundle.sha") --http-port $PORT_PKG --packaging-commit ${HEAD:0:8} --force $qargs && for f in Wipe-29.ps1 Reboot-29.ps1 Launch-Client-29.ps1; do printf '\xEF\xBB\xBF' | cat - $OPS/dot29/\$f > $SHARE/\$f; done && cd $SHARE && rm -f stage-$RUN.json upgrade-$RUN-DONE.txt steady-$RUN-DONE.txt wipe-DONE.txt fresh-$RUN-DONE.txt"; }
  rdp(){ h "DISPLAY=:29 xdotool search --name 172.19.103.29 >/dev/null 2>&1 || bash $OPS/host/restart-rdp29.sh"; }
  stage(){ rdp; h "rm -f $SHARE/stage-$RUN.json"; h "bash $OPS/host/run29p.sh 'xdai\\Stage-$RUNU-29.ps1' 10 stage-$RUN" >/dev/null; wait_share "stage-$RUN.json" 'STAGED_VERIFIED' 1800 >/dev/null; echo STAGED_VERIFIED; }
  upgrade(){ rdp; h "rm -f $SHARE/upgrade-$RUN-DONE.txt $SHARE/upgrade-$RUN-state.json $SHARE/upgrade-$RUN-ERROR.txt"; h "bash $OPS/host/launch-elev.sh 'xdai\\Upgrade-$RUNU-29.ps1' up-$RUN" >/dev/null; wait_share "upgrade-$RUN-DONE.txt" 'SCENARIO2_UPGRADE_PASS' 3600 || { echo "scenario 2 failed; see $SHARE/upgrade-$RUN-state.json (exit 3010 → ops/host/reboot-chain.sh $RUN)"; return 1; }; }
  steady(){ local tag="$1"; rdp; h "rm -f $SHARE/steady-$RUN-DONE.txt; bash $OPS/host/launch-elev.sh 'xdai\\Steady-$RUNU-29.ps1' st-$RUN-$tag" >/dev/null; wait_share "steady-$RUN-DONE.txt" 'DONE' 900 >/dev/null; h "cp $SHARE/steady-$RUN.json $SHARE/steady-$RUN-$tag.json; python3 -c \"import json;d=json.load(open('$SHARE/steady-$RUN.json',encoding='utf-8-sig'));print('steady',d['seconds'],'s exit',d['exit'],d['lines'][-1][:80])\""; }
  wipe(){ rdp; h "rm -f $SHARE/wipe-DONE.txt $SHARE/wipe-state.json"; h "bash $OPS/host/launch-elev.sh 'xdai\\Wipe-29.ps1' wipe-$RUN" >/dev/null; wait_share "wipe-DONE.txt" 'WIPE_CLEAN' 1800; }
  fresh(){ rdp; h "rm -f $SHARE/fresh-$RUN-DONE.txt $SHARE/fresh-$RUN-state.json $SHARE/fresh-$RUN-ERROR.txt"; h "bash $OPS/host/launch-elev.sh 'xdai\\Fresh-$RUNU-29.ps1' fr-$RUN" >/dev/null; wait_share "fresh-$RUN-DONE.txt" 'SCENARIO1_FRESH_PASS' 3600; }
  word(){ rdp; h "bash $OPS/host/word-walk.sh $RUN ${N}1 $HOSTDIR/word-$RUN" | tail -3 | tee "$STATE/word.txt"; mkdir -p ~/Downloads/XDisplayAI-0.1.4-dev-s63f-$RUN-word; rsync -aq -e ssh "$HOST:$HOSTDIR/word-$RUN/" ~/Downloads/XDisplayAI-0.1.4-dev-s63f-$RUN-word/; grep -q '^SAVE_GATE SAVED' "$STATE/word.txt"; }
  release(){ PORT_RECV=$(cat "$STATE/recv.port"); h "python3 -I $HOSTDIR/make-evidence-$RUN.py | tail -1; mkdir -p $ROOT/$RUN && cp $SHARE/windows-pass-dot29.json $ROOT/$RUN/" | tee "$STATE/evidence.txt"; grep -q 'fresh_ok True old_ok True steady_ok True' "$STATE/evidence.txt"
    qgac "& T:\logs\Invoke-VerifyPass.ps1 -Run $RUN -EvidenceUrl http://172.19.103.18:18049/$RUN/windows-pass-dot29.json"
    local last; while :; do sleep 60; last=$(qgac "Get-Content 'T:\logs\\$RUN-verify-pass.stdout.log' -Tail 1 -ErrorAction SilentlyContinue" | tr -d '\r' | tail -1); echo "$(date +%H:%M) $last"; [[ "$last" == "EXIT 0" ]] && break; [[ "$last" == EXIT* ]] && { qgac "Get-Content 'T:\logs\\$RUN-verify-pass.stdout.log' -Tail 40"; return 1; }; done
    qgac "& T:\logs\Upload-DistMeta.ps1 -Run $RUN -ReceiverUrl http://172.19.103.18:$PORT_RECV/" | tail -3
    h "rm -f $PKG/NOT_READY.txt; python3 -I $OPS/host/verify-dist.py $PKG | tail -1; grep -o '\"status\": *\"[a-z_]*\"' $PKG/release-status.json; rm -rf /dev/shm/xdai-deliver-$RUN && mkdir -p /dev/shm/xdai-deliver-$RUN && cp -al $PKG/. /dev/shm/xdai-deliver-$RUN/ && ls /dev/shm/xdai-deliver-$RUN | wc -l" | tee "$STATE/release.txt"; grep -q '"status": *"pass"' "$STATE/release.txt"; }
  # the package goes to Downloads as soon as it is built (…-unverified, with NOT_READY.txt) while acceptance runs; delivery
  # then proves the installer payload is byte-identical to that early copy (only release markers and pin timestamps differ)
  early(){ local D=~/Downloads/XDisplayAI-0.1.4-dev-s63f-$RUN-unverified; mkdir -p "$D"; rsync -a -e ssh "$HOST:$PKG/" "$D/"; python3 -I ops/host/verify-dist.py "$D" | tail -1; (cd "$D" && shasum -a 256 *) > "$STATE/early.sha256"; echo "EARLY $D ($(ls "$D" | wc -l | tr -d ' ') files, bundle $(cat "$STATE/bundle.sha"), not accepted yet)"; }
  deliver(){ local D=~/Downloads/XDisplayAI-0.1.4-dev-s63f-$RUN; mkdir -p "$D"; rsync -a -e ssh "$HOST:/dev/shm/xdai-deliver-$RUN/" "$D/"; python3 -I ops/host/verify-dist.py "$D" | tail -1; echo "DELIVERED $D ($(ls "$D" | wc -l | tr -d ' ') files, bundle $(cat "$STATE/bundle.sha"))"
    if [ -s "$STATE/early.sha256" ]; then local markers='NOT_READY.txt|release-status.json|artifacts-dev.json|input-pins.json|cached-release-pins.json' diff_; diff_=$(diff <(grep -vE "  ($markers)\$" "$STATE/early.sha256" | sort -k2) <(cd "$D" && shasum -a 256 * | grep -vE "  ($markers)\$" | sort -k2)) && echo "EARLY_COPY_IDENTICAL installer, MSI and cabs match the -unverified copy" || { echo "EARLY_COPY_DIFFERS"; echo "$diff_"; return 1; }; fi; }
  if [ "$DELIVER_ONLY" = 1 ]; then phase release release; phase deliver deliver; return; fi
  phase overlay overlay; phase build build; phase upload upload; phase early early; phase render render; phase stage stage; phase upgrade upgrade; phase steady_after_upgrade steady after-upgrade
  phase wipe wipe; phase fresh fresh; phase steady_after_fresh steady after-fresh; [ "$WORD" = 1 ] && phase word word
  phase release release; phase deliver deliver; echo "ALL_DONE $RUN"; }

cmd_backend(){ # backend <rev>: new backend source on the builder + pins; then review `git diff`, commit, ops/one-click.sh package rN
  local REV="$1" SNAP ROOT TAG; [ -n "$REV" ] || { echo "usage: backend <rev>"; exit 2; }
  TAG=$(git -C ~/Documents/tricolor_work/ai-orchestration-page-engineering-unified tag --points-at "$REV" | grep '^prod/' | tail -1 || true); TAG=${TAG:-$REV}   # a pkg/ fix branch has no prod/ tag: pipefail must not end the run silently
  SNAP=$(mktemp -d)/backend-source.tar.gz; python3 -I ops/host/backend-snapshot.py make --rev "$REV" --out "$SNAP" || exit 1
  sync_ops; ROOT=$(overlay_root); [ -n "$ROOT" ] || { echo "no overlay server on 18049"; exit 2; }
  scp -q "$SNAP" "$HOST:$ROOT/backend-source.tar.gz"
  qgac "\$ErrorActionPreference='Stop'; \$base='T:\source-e2e27dd8\windows-packaging\inputs\backend'; \$old=\"\$base\source\"; \$new=\"\$base\source.next\"; \$tgz='T:\xfer\backend-source.tar.gz'
New-Item -ItemType Directory -Force T:\xfer,T:\backup | Out-Null; & curl.exe --noproxy '*' -fsSL -o \$tgz 'http://172.19.103.18:18049/backend-source.tar.gz'
if (Test-Path \$new) { Remove-Item \$new -Recurse -Force }; New-Item -ItemType Directory \$new | Out-Null; & tar.exe -xzf \$tgz -C \$new; if (\$LASTEXITCODE) { throw 'extract failed' }
Copy-Item \"\$old\external\" \"\$new\external\" -Recurse -Force   # submodule tree (xd_render_cli sources) carried over; git archive does not include it
Copy-Item \"\$new\db\migrations\*.sql\" \"\$base\migrations\" -Force   # migrations are additive; the installer skips applied ones
\$bk='T:\backup\backend-source-' + ([IO.File]::ReadAllText(\"\$old\SOURCE_REVISION.txt\")).Trim().Substring(0,9); if (Test-Path \$bk) { Remove-Item \$bk -Recurse -Force }
Move-Item \$old \$bk; Move-Item \$new \$old; 'BUILDER_BACKEND ' + ([IO.File]::ReadAllText(\"\$old\SOURCE_REVISION.txt\")).Trim() + ' files=' + (Get-ChildItem \$old -Recurse -File).Count + ' old->' + \$bk"
  python3 -I ops/host/backend-snapshot.py pin --rev "$REV" --tag "$TAG"
  echo "next: review git diff (and every NEEDS A PERSON line), commit, then ops/one-click.sh package rN --prev <last run> --baseline <last delivered>"; }

cmd_backend_update(){ # backend-update <rev>: hot-update zip only
  local REV="$1" OUT; [ -n "$REV" ] || { echo "usage: backend-update <rev>"; exit 2; }
  OUT=~/Downloads/XDisplayAI-backend-$(echo "$REV" | tr '/' '-').zip
  python3 -I ops/host/backend-snapshot.py make --rev "$REV" --out "$OUT" || exit 1
  echo "on an installed machine (admin): powershell -ExecutionPolicy Bypass -File \"C:\\Program Files\\XDisplayAI\\scripts\\update\\Update-BackendSource.ps1\" -SourcePath <path to the zip>"
  echo "it refuses (and says why) when the change needs a full package: new Python dependencies, a new migration, a new font"; }

case "${1:-}" in client) shift; cmd_client "$@";; package) shift; cmd_package "$@";; backend) shift; cmd_backend "$@";; backend-update) shift; cmd_backend_update "$@";; *) sed -n 2,6p "$0"; exit 2;; esac
