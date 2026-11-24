#!/usr/bin/env python3
"""Re-pin the cached Windows client (Xdisplay.exe) in every place the build checks it.

usage: pin-client.py --sha <64 hex> --bytes <n> --git-tip <commit8> [--branch <name>] [--builder-path <T:\\...>] --note "<why>"
Run from anywhere inside the repo; edits build-offline-package.ps1, ci/CachedRelease.ps1,
tests/Test-CachedReleasePackaging.ps1 and manifests/pins/offline-inputs.s63f.json, then prints the diff stat.
"""
import argparse, json, pathlib, re, subprocess, sys
ap = argparse.ArgumentParser()
ap.add_argument('--sha', required=True); ap.add_argument('--bytes', required=True, type=int)
ap.add_argument('--git-tip', required=True); ap.add_argument('--branch', default=None)
ap.add_argument('--builder-path', default=None); ap.add_argument('--note', required=True)
a = ap.parse_args()
sha = a.sha.upper()
if not re.fullmatch(r'[0-9A-F]{64}', sha): sys.exit('sha must be 64 hex')
root = pathlib.Path(subprocess.check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip()) / 'windows-packaging'
pins_path = root / 'manifests/pins/offline-inputs.s63f.json'
pins = json.loads(pins_path.read_text(encoding='utf-8-sig'))
old_sha, old_bytes = pins['client']['sha256'], pins['client']['bytes']
if old_sha == sha and old_bytes == a.bytes: sys.exit('already pinned')
for rel in ('build-offline-package.ps1', 'ci/CachedRelease.ps1', 'tests/Test-CachedReleasePackaging.ps1'):
    p = root / rel; s = p.read_text(encoding='utf-8-sig')
    n = s.count(old_sha) + s.count(str(old_bytes))
    if n == 0: sys.exit(f'{rel}: old pin not found')
    p.write_bytes(b'\xef\xbb\xbf' + s.replace(old_sha, sha).replace(str(old_bytes), str(a.bytes)).encode('utf-8'))
c = pins['client']; c['sha256'] = sha; c['bytes'] = a.bytes; c['gitTip'] = a.git_tip; c['note'] = a.note
if a.branch: c['gitBranch'] = a.branch
if a.builder_path: c['builderPath'] = a.builder_path
pins_path.write_text(json.dumps(pins, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
print(subprocess.check_output(['git', 'diff', '--stat', '--', str(root)], text=True))
