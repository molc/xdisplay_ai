#!/bin/bash
# usage: pack-client.sh <xdisplay-repo> <commit> <out.tar.gz>
# Source archive for ops/one-click.sh client: tracked files of <commit> under prefix xdisplay/, minus docs/agent dirs
# (_bmad-output has a file literally named "c-200-*.md" — Windows tar cannot create it, see 2026-11-25).
set -euo pipefail
REPO="$1"; COMMIT="$2"; OUT="$3"
cd "$REPO"
# only what build-xdisplay-from-source.ps1 reads: src (Xdisplay_V2.pro, caesium.dll, UpdateUnpack.exe), data (runtime templates),
# res (fonts/pinyin), bin, images, root logos. simulator/tests/docs carry Chinese and "c-200-*.md" names that Windows tar rejects.
# tests/integration/c126…: the Windows client gate (Build-Client.ps1.tmpl) builds and runs it after the client compiles
git archive --format=tar.gz --prefix=xdisplay/ -o "$OUT" "$COMMIT" -- src data res bin images logo.png logo_about.png qrcode_about.jpg \
  tests/integration/c126_atomic_project_save_v1 tests/integration/c105_image_assets_v1/c105_image_assets_common.pri tests/support
if tar tzf "$OUT" | grep -q -E '[:*?"<>|]'; then echo "archive still has Windows-illegal names"; exit 1; fi
echo "$OUT $(shasum -a 256 "$OUT" | cut -c1-64) $(tar tzf "$OUT" | wc -l | tr -d ' ') entries"
