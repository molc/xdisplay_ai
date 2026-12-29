#!/usr/bin/env python3
"""Backend source snapshot for the Windows package, and the pins that go with it.

  make --rev <rev> --out <file.zip|file.tar.gz>
      The backend files the package ships (app config data db docker scripts + root build files), the fonts the
      browser solver loads (copied from the client repo's res/, which the backend vendors byte for byte) and
      SOURCE_REVISION/TAG/SUBMODULE.txt. A .zip is a hot-update package for
      "C:\\Program Files\\XDisplayAI\\scripts\\update\\Update-BackendSource.ps1 -SourcePath <zip>";
      a .tar.gz is the builder's inputs\\backend\\source (one-click.sh backend uploads it).
  pin --rev <rev> --tag <tag>
      Rewrites the packaging pins (revision, tag, prompt contract read from the backend's app/config.py) and prints
      what still needs a person: new Python dependencies, new migrations, new fonts.
"""
import argparse, ast, hashlib, io, json, os, pathlib, re, subprocess, sys, tarfile, time, zipfile

PACKAGING = pathlib.Path(__file__).resolve().parents[2]
HOME = pathlib.Path.home()
DEFAULT_BACKEND = HOME / 'Documents/tricolor_work/ai_orchestration'
DEFAULT_CLIENT = HOME / 'Documents/tricolor_work/xdisplay'
SHIPPED_DIRS = ['app', 'config', 'data', 'db', 'docker', 'scripts']
SHIPPED_ROOT_FILES = ['.dockerignore', '.env.example', '.env.orches.example', '.gitmodules', 'docker-compose.local.yml',
                      'docker-compose.orches.yml', 'docker-compose.yml', 'Dockerfile', 'Dockerfile.embedding',
                      'pyproject.toml', 'uv.lock']
PINS = PACKAGING / 'manifests/pins/offline-inputs.s63f.json'
CORRECTNESS = PACKAGING / 'src/scripts/common/InstallerCorrectness.ps1'
TAG_SITES = [   # (file, regex with the tag between group 1 and group 2)
    ('manifests/pins/offline-inputs.s63f.json', r'("requiredTag": ")[^"]*(")'),
    ('src/scripts/common/InstallerCorrectness.ps1', r"(function Get-ApprovedBackendTag \{\s*return ')[^']*(')"),
    ('tests/Test-S63fPackagingContract.ps1', r"(\(Get-ApprovedBackendTag\) -eq ')[^']*(')"),
    ('tests/Test-S63fPackagingContract.ps1', r"(SOURCE_TAG\.txt'\), \")[^`]*(`n\")"),
    ('tests/Test-S63fPackagingContract.ps1', r"('xdisplayai\.packaging\.tag' = ')[^']*(')"),
]
FONTS_INSTALLER = PACKAGING / 'src/scripts/install/Install-NativeBackend.ps1'


def git(repo, *args, binary=False):
    out = subprocess.run(['git', '-C', str(repo), *args], check=True, capture_output=True).stdout
    return out if binary else out.decode()


def required_fonts(backend, rev):
    """Font files the browser solver loads from data/fonts at this revision."""
    source = git(backend, 'show', f'{rev}:app/browser_solver/client_font.py')
    return sorted(set(re.findall(r'FONT_DIR\s*/\s*"([^"]+\.(?:ttf|otf))"', source)))


def snapshot_members(backend, client, rev, client_ref):
    full = git(backend, 'rev-parse', f'{rev}^{{commit}}').strip()
    present_root = [f for f in SHIPPED_ROOT_FILES if subprocess.run(['git', '-C', str(backend), 'cat-file', '-e', f'{full}:{f}'], capture_output=True).returncode == 0]
    archive = git(backend, 'archive', '--format=tar', full, '--', *SHIPPED_DIRS, *present_root, binary=True)
    members = {}
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        for info in tar.getmembers():
            if info.isfile() and not info.name.endswith('.DS_Store'):
                members[info.name] = tar.extractfile(info).read()
    for font in required_fonts(backend, full):
        members[f'data/fonts/{font}'] = git(client, 'show', f'{client_ref}:res/{font}', binary=True)
    gitlink = git(backend, 'ls-tree', full, 'external/xdisplay').split()
    tag = ''
    for line in git(backend, 'tag', '--points-at', full).split():
        if line.startswith('prod/'):
            tag = line
    members['SOURCE_REVISION.txt'] = (full + '\n').encode()
    members['SOURCE_TAG.txt'] = ((tag or rev) + '\n').encode()
    members['SOURCE_SUBMODULE.txt'] = (f'path=external/xdisplay\ncommit={gitlink[2] if len(gitlink) > 2 else ""}\n').encode()
    bad = [n for n in members if re.search(r'[:*?"<>|]|[. ]$|[. ]/', n)]
    if bad:
        sys.exit('names Windows cannot create: ' + ', '.join(bad[:5]))
    return full, members


def cmd_make(a):
    full, members = snapshot_members(a.backend, a.client, a.rev, a.client_ref)
    if b'strict_design_assembly_binding_enabled' in members['app/config.py']:
        sys.exit(f'{full[:10]} still has the assembly switch (default off); the package no longer sets it, so page plans would be off')
    out = pathlib.Path(a.out)
    now = time.time()
    if out.suffix == '.zip':
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
            for name in sorted(members):
                z.writestr(zipfile.ZipInfo(name, time.localtime(now)[:6]), members[name], zipfile.ZIP_DEFLATED)
    else:
        with tarfile.open(out, 'w:gz', format=tarfile.PAX_FORMAT) as t:   # python tarfile: no macOS ._ files
            for name in sorted(members):
                info = tarfile.TarInfo(name); info.size = len(members[name]); info.mtime = now; info.mode = 0o644
                t.addfile(info, io.BytesIO(members[name]))
    print(f'{out} rev={full[:9]} files={len(members)} bytes={out.stat().st_size} sha256={hashlib.sha256(out.read_bytes()).hexdigest()}')


def settings_defaults(backend, rev):
    """Settings field defaults from app/config.py, read with ast (no backend dependencies needed)."""
    tree = ast.parse(git(backend, 'show', f'{rev}:app/config.py'))
    found = {}
    for node in ast.walk(tree):
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name) and node.value is not None:
            value = node.value
            if isinstance(value, ast.Call) and value.args:
                value = value.args[0]
            try:
                found[node.target.id] = ast.literal_eval(value)
            except ValueError:
                pass
    if 'prompt_versions' not in found:   # s127 (30-758): default_prompt_versions() = the one v*.md per role in app/prompts
        found['prompt_versions'] = prompt_pins_default(backend, rev)
    return found['prompt_versions'], found['browser_solver_page_html_prompt_version'], found['browser_solver_engineering_stylesheet_contract_version']


def prompt_pins_default(backend, rev):
    """app/prompt_pins.py default_prompt_versions() at `rev`: ROLES in order, CHOSEN_AMONG_SEVERAL or the role's only v*.md."""
    consts = {}
    for node in ast.parse(git(backend, 'show', f'{rev}:app/prompt_pins.py')).body:
        if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name):
            try:
                consts[node.targets[0].id] = ast.literal_eval(node.value)
            except ValueError:
                pass
    names = git(backend, 'ls-tree', '-r', '--name-only', rev, 'app/prompts').split()
    pins = []
    for role in consts['ROLES']:
        seen = sorted(n.rsplit('/', 1)[1][:-3] for n in names if re.fullmatch(rf'app/prompts/{role}/v[^/]*\.md', n))
        chosen = consts['CHOSEN_AMONG_SEVERAL'].get(role)
        if not chosen and len(seen) != 1:
            sys.exit(f'prompt role {role} must have exactly one v*.md at {rev}, found {seen}')
        pins.append(f'{role}:{chosen or seen[0]}')
    return ','.join(pins)


def tracked_files():
    out = subprocess.run(['git', '-C', str(PACKAGING), 'ls-files', '--', 'ci', 'src', 'tests', 'manifests', 'build-offline-package.ps1'],
                         check=True, capture_output=True, text=True).stdout.split()
    return [PACKAGING / f for f in out]


def rewrite(path, pairs):
    raw = path.read_bytes(); bom = raw[:3] == b'\xef\xbb\xbf'; text = (raw[3:] if bom else raw).decode('utf-8')
    new = text
    for old, repl in pairs:
        new = new.replace(old, repl)
    if new != text:
        path.write_bytes((b'\xef\xbb\xbf' if bom else b'') + new.encode('utf-8'))
        return True
    return False


def cmd_pin(a):
    pins = json.loads(PINS.read_text(encoding='utf-8'))
    b = pins['backend']
    old_full, old_prefix, old_tag = b['requiredRevisionFull'], b['requiredRevisionPrefix'], b['requiredTag']
    full = git(a.backend, 'rev-parse', f'{a.rev}^{{commit}}').strip()
    prefix, tag = full[:9], a.tag
    table, page_html, stylesheet = settings_defaults(a.backend, full)
    old_table, old_page, old_sheet = pins['promptPins'], pins['browserSolverPageHtmlPromptVersion'], pins['browserSolverEngineeringStylesheetContractVersion']

    # 1. revision and tag everywhere the packaging pins them (Docker companion tags follow: Docker mode is dormant)
    old_series = re.search(r'orchestration-app:(s\d+)-' + old_prefix, PINS.read_text(encoding='utf-8'))
    new_series = re.match(r'prod/(s\d+)', tag)
    pairs = [(old_full, full), (old_prefix, prefix), (f"'{old_tag}'", f"'{tag}'"), (f'"{old_tag}"', f'"{tag}"'), (f'{old_tag}`n', f'{tag}`n')]
    if old_series and new_series:   # Docker-mode companion image tag s<NN>-<rev9>
        pairs.append((f'{old_series.group(1)}-{prefix}', f'{new_series.group(1)}-{prefix}'))
    # 2. prompt contract
    pairs += [(f"'{old_table}'", f"'{table}'"), (f'"{old_table}"', f'"{table}"'),
              (f"return '{old_page}'", f"return '{page_html}'"), (f"browserSolverPageHtmlPromptVersion -eq '{old_page}'", f"browserSolverPageHtmlPromptVersion -eq '{page_html}'"),
              (f'PAGE_HTML_PROMPT_VERSION={old_page}', f'PAGE_HTML_PROMPT_VERSION={page_html}'),
              (f"return '{old_sheet}'", f"return '{stylesheet}'") if old_sheet != stylesheet else ('', '')]
    pairs = [p for p in pairs if p[0] and p[0] != p[1]]
    changed = [str(f.relative_to(PACKAGING)) for f in tracked_files() if f.exists() and rewrite(f, pairs)]
    # The tag is set in its own places too: when the old pin's tag was a bare revision (int/* pins), the
    # prefix pair above already turned it into the new prefix and the tag pairs no longer match (r44 failed on that).
    for rel, pat in TAG_SITES:
        f = PACKAGING / rel
        raw = f.read_bytes(); bom = raw[:3] == b'\xef\xbb\xbf'; text = (raw[3:] if bom else raw).decode('utf-8')
        new = re.sub(pat, lambda m: m.group(1) + tag + m.group(2), text)
        if new != text:
            f.write_bytes((b'\xef\xbb\xbf' if bom else b'') + new.encode('utf-8'))
            changed.append(rel) if rel not in changed else None

    # author-card pins follow the agents' versions in the new table
    text = CORRECTNESS.read_text(encoding='utf-8-sig')
    m = re.search(r"(function Get-S63fAuthorAgentPromptPins \{\s*return ')([^']*)(')", text)
    versions = dict(item.split(':', 1) for item in table.split(',') if ':' in item)
    author = ','.join(f"{k}:{versions.get(k, v)}" for k, v in (i.split(':', 1) for i in m.group(2).split(',')))
    if author != m.group(2):
        rewrite(CORRECTNESS, [(m.group(0), m.group(1) + author + m.group(3))])

    pins = json.loads(PINS.read_text(encoding='utf-8'))
    pins['backend']['appTree'] = (f'{tag} {prefix} (previous pin {old_tag} {old_prefix}); snapshot = ops/host/backend-snapshot.py make: '
                                  'app config data db docker scripts + root build files, fonts from the client res/, SOURCE_*.txt')
    pins['promptPins'] = table
    pins['browserSolverPageHtmlPromptVersion'] = page_html
    pins['browserSolverEngineeringStylesheetContractVersion'] = stylesheet
    PINS.write_text(json.dumps(pins, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')

    print(f'pinned backend {tag} {prefix} (was {old_tag} {old_prefix}); PAGE_HTML {old_page}->{page_html}, STYLESHEET {old_sheet}->{stylesheet}')
    if table != old_table:
        print('prompt table:', table)
    print('changed:', ', '.join(sorted(set(changed + ['manifests/pins/offline-inputs.s63f.json']))))

    # what a pin cannot fix
    warnings = []
    if git(a.backend, 'diff', '--stat', old_full, full, '--', 'pyproject.toml', 'uv.lock').strip():
        warnings.append('pyproject.toml / uv.lock changed: rebuild the native runtime kit (ops/nodocker) before packaging')
    new_migrations = git(a.backend, 'diff', '--name-only', '--diff-filter=A', old_full, full, '--', 'db/migrations').split()
    if new_migrations:
        warnings.append('new migrations (one-click.sh backend copies them into inputs\\backend\\migrations): ' + ', '.join(new_migrations))
    installed_fonts = set(re.findall(r"File = '([^']+)'", FONTS_INSTALLER.read_text(encoding='utf-8-sig')))
    missing = [f for f in required_fonts(a.backend, full) if f not in installed_fonts]
    if missing:
        warnings.append('fonts the installer does not install yet (add to Install-NativeFonts): ' + ', '.join(missing))
    removed = [k for k in re.findall(r'^\s+([a-z_]+)\s*:', git(a.backend, 'show', f'{old_full}:app/config.py'), re.M)
               if k not in re.findall(r'^\s+([a-z_]+)\s*:', git(a.backend, 'show', f'{full}:app/config.py'), re.M)]
    if removed:
        warnings.append('settings removed (drop their XDISPLAY_AI_* keys from src/templates/env/backend.env.tmpl if set): ' + ', '.join(removed))
    for w in warnings:
        print('NEEDS A PERSON:', w)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--backend', type=pathlib.Path, default=DEFAULT_BACKEND)
    ap.add_argument('--client', type=pathlib.Path, default=DEFAULT_CLIENT)
    ap.add_argument('--client-ref', default='origin/codex/int-6001')
    sub = ap.add_subparsers(dest='cmd', required=True)
    m = sub.add_parser('make'); m.add_argument('--rev', required=True); m.add_argument('--out', required=True)
    p = sub.add_parser('pin'); p.add_argument('--rev', required=True); p.add_argument('--tag', required=True)
    a = ap.parse_args()
    {'make': cmd_make, 'pin': cmd_pin}[a.cmd](a)


if __name__ == '__main__':
    main()
