#!/bin/bash
# usage: pack-client.sh <xdisplay-repo> <commit> <out.tar.gz>
# Source archive for ops/one-click.sh client: tracked files of <commit> under prefix xdisplay/, minus docs/agent dirs
# (_bmad-output has a file literally named "c-200-*.md" — Windows tar cannot create it, see 2026-11-25).
set -euo pipefail
REPO="$1"; COMMIT="$2"; OUT="$3"
cd "$REPO"
# top-level entries minus the excluded dirs (a flat file list would overflow one git archive call)
PATHS=$(git ls-tree --name-only "$COMMIT" | grep -v -E '^(_bmad-output|\.devin|\.cursor|\.worktrees|docs|uat)$')
# shellcheck disable=SC2086
git archive --format=tar.gz --prefix=xdisplay/ -o "$OUT" "$COMMIT" -- $PATHS
if tar tzf "$OUT" | grep -q -E '[:*?"<>|]'; then echo "archive still has Windows-illegal names"; exit 1; fi
echo "$OUT $(shasum -a 256 "$OUT" | cut -c1-64) $(tar tzf "$OUT" | wc -l | tr -d ' ') entries"
