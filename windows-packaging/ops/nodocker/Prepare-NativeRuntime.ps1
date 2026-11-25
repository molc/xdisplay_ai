<#
.SYNOPSIS
  Build the pinned native backend runtime tree on the Windows builder: inputs\runtime\native\{python,pgsql,browsers,winsw,ocr-models}
  plus native-runtime.json (component versions, file count, bytes, tree SHA256). Run detached; status in T:\logs\native-runtime-status.txt.
.DESCRIPTION
  The kit (downloaded once on the control Mac, served from the host) is verified against kit-manifest.json before use.
  Python: CPython 3.11.9 embeddable + offline wheels (req-win.txt) + the packaging compat modules fcntl.py/resource.py.
  PostgreSQL 15.13 binaries (bin/lib/share only) + pgvector 0.8.6 Windows build. Chromium headless shell 1194 laid out the
  way Playwright 1.56 expects (PLAYWRIGHT_BROWSERS_PATH). WinSW 2.14.0 wraps the Python services. OCR models from
  docker/strict-ocr/model-manifest.json. Smoke: imports, fcntl lock semantics, Playwright headless launch, initdb +
  pgvector on a scratch data dir. -ReuseRoot lets an earlier feasibility tree (T:\work\nd) stand in for the slow
  pip install / zip extraction; the content is identical (same wheels, same zip).
#>
param(
    [string]$KitUrl = 'http://172.19.103.18:18049/nd',
    [string]$OutRoot = 'T:\source-e2e27dd8\windows-packaging\inputs\runtime\native',
    [string]$WorkRoot = 'T:\work\native-runtime-build',
    [string]$ReuseRoot = 'T:\work\nd',
    [string]$Logs = 'T:\logs'
)
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$status = Join-Path $Logs 'native-runtime-status.txt'
function L([string]$s) { Add-Content -LiteralPath $status -Value ((Get-Date -Format o) + ' ' + $s) }
function Run([string]$exe, [string]$argList, [string]$cwd, [string]$tag) {
    $sp = @{ FilePath = $exe; WorkingDirectory = $cwd; NoNewWindow = $true; Wait = $true; PassThru = $true
             RedirectStandardOutput = (Join-Path $Logs "native-runtime-$tag-out.txt"); RedirectStandardError = (Join-Path $Logs "native-runtime-$tag-err.txt") }
    if ($argList) { $sp.ArgumentList = $argList }
    return (Start-Process @sp).ExitCode
}
function Copy-Tree([string]$from, [string]$to) { & robocopy.exe $from $to /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 | Out-Null; if ($LASTEXITCODE -ge 8) { throw "robocopy $from -> $to exit $LASTEXITCODE" } }
try {
    Set-Content -LiteralPath $status -Value 'START'
    $kit = Join-Path $WorkRoot 'kit'
    if (Test-Path $WorkRoot) { cmd /c "rmdir /s /q `"$WorkRoot`"" }
    New-Item -ItemType Directory -Force -Path $kit | Out-Null

    L 'KIT'
    & curl.exe --noproxy '*' -fsSL -o (Join-Path $kit 'kit-manifest.json') "$KitUrl/kit-manifest.json"; if ($LASTEXITCODE -ne 0) { throw 'kit-manifest download' }
    $kitManifest = Get-Content -Raw (Join-Path $kit 'kit-manifest.json') | ConvertFrom-Json
    foreach ($entry in $kitManifest.files) {
        $dst = Join-Path $kit $entry.name
        & curl.exe --noproxy '*' -fsSL -o $dst "$KitUrl/$($entry.name)"; if ($LASTEXITCODE -ne 0) { throw "download $($entry.name)" }
        $h = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($h -ne $entry.sha256) { throw "kit hash mismatch $($entry.name): $h" }
    }
    L ('KIT_VERIFIED ' + @($kitManifest.files).Count + ' files')

    if (Test-Path $OutRoot) { cmd /c "rmdir /s /q `"$OutRoot`"" }
    New-Item -ItemType Directory -Force -Path $OutRoot | Out-Null
    $py = Join-Path $OutRoot 'python'; $pg = Join-Path $OutRoot 'pgsql'

    L 'PYTHON'
    $reusePy = Join-Path $ReuseRoot 'py'
    if (Test-Path (Join-Path $reusePy 'Lib\site-packages\uvicorn')) {
        Copy-Tree $reusePy $py; L "PYTHON_REUSED $reusePy"
    } else {
        New-Item -ItemType Directory -Force -Path $py | Out-Null
        & tar.exe -xf (Join-Path $kit 'python-3.11.9-embed-amd64.zip') -C $py; if ($LASTEXITCODE -ne 0) { throw 'extract python' }
        $pth = Join-Path $py 'python311._pth'
        (Get-Content $pth) -replace '^#import site', 'import site' | Set-Content $pth -Encoding ASCII
        $wheels = Join-Path $kit 'wheels'; New-Item -ItemType Directory -Force -Path $wheels | Out-Null
        & tar.exe -xzf (Join-Path $kit 'wheels.tar.gz') -C $wheels; if ($LASTEXITCODE -ne 0) { throw 'extract wheels' }
        $x = Run (Join-Path $py 'python.exe') "`"$(Join-Path $kit 'get-pip.py')`" --no-index --find-links `"$wheels`" --no-warn-script-location" $py 'getpip'; if ($x -ne 0) { throw "get-pip $x" }
        $x = Run (Join-Path $py 'python.exe') "-m pip install --no-index --no-cache-dir --no-warn-script-location --find-links `"$wheels`" -r `"$(Join-Path $kit 'req-win.txt')`"" $py 'pip'; if ($x -ne 0) { throw "pip install $x" }
    }
    $site = Join-Path $py 'Lib\site-packages'
    foreach ($m in 'fcntl.py', 'resource.py') { Copy-Item -LiteralPath (Join-Path $kit "compat-$m") -Destination (Join-Path $site $m) -Force }
    Get-ChildItem -LiteralPath $site -Filter '__pycache__' -Directory -ErrorAction SilentlyContinue | Out-Null

    L 'POSTGRES'
    $reusePg = Join-Path $ReuseRoot 'pgsql'
    $pgSource = $reusePg
    if (-not (Test-Path (Join-Path $reusePg 'bin\pg_ctl.exe'))) {
        & tar.exe -xf (Join-Path $kit 'postgresql-15.13-1-windows-x64-binaries.zip') -C $WorkRoot; if ($LASTEXITCODE -ne 0) { throw 'extract postgresql' }
        $pgSource = Join-Path $WorkRoot 'pgsql'
    }
    foreach ($d in 'bin', 'lib', 'share') { Copy-Tree (Join-Path $pgSource $d) (Join-Path $pg $d) }
    & tar.exe -xf (Join-Path $kit 'vector.v0.8.6-pg15.zip') -C $pg; if ($LASTEXITCODE -ne 0) { throw 'extract pgvector' }
    if (-not (Test-Path (Join-Path $pg 'lib\vector.dll'))) { throw 'pgvector dll missing' }

    L 'BROWSERS'
    $shell = Join-Path $OutRoot 'browsers\chromium_headless_shell-1194'
    New-Item -ItemType Directory -Force -Path $shell | Out-Null
    & tar.exe -xf (Join-Path $kit 'chromium-headless-shell-win64.zip') -C $shell; if ($LASTEXITCODE -ne 0) { throw 'extract chromium headless shell' }
    if (-not (Test-Path (Join-Path $shell 'chrome-win\headless_shell.exe'))) { throw 'headless_shell.exe missing' }
    Set-Content -LiteralPath (Join-Path $shell 'INSTALLATION_COMPLETE') -Value '' -Encoding ASCII
    Set-Content -LiteralPath (Join-Path $shell 'chrome-win\DEPENDENCIES_VALIDATED') -Value '' -Encoding ASCII
    # Playwright on Windows validates browser DLL dependencies with winldd (PrintDeps.exe) before launching
    $winldd = Join-Path $OutRoot 'browsers\winldd-1007'
    New-Item -ItemType Directory -Force -Path $winldd | Out-Null
    & tar.exe -xf (Join-Path $kit 'winldd-win64.zip') -C $winldd; if ($LASTEXITCODE -ne 0) { throw 'extract winldd' }
    if (-not (Test-Path (Join-Path $winldd 'PrintDeps.exe'))) { throw 'PrintDeps.exe missing' }
    Set-Content -LiteralPath (Join-Path $winldd 'INSTALLATION_COMPLETE') -Value '' -Encoding ASCII

    L 'WINSW_OCR'
    New-Item -ItemType Directory -Force -Path (Join-Path $OutRoot 'winsw'), (Join-Path $OutRoot 'ocr-models') | Out-Null
    Copy-Item -LiteralPath (Join-Path $kit 'WinSW-x64.exe') -Destination (Join-Path $OutRoot 'winsw\WinSW-x64.exe')
    & tar.exe -xzf (Join-Path $kit 'ocr-models.tar.gz') -C (Join-Path $OutRoot 'ocr-models'); if ($LASTEXITCODE -ne 0) { throw 'extract ocr models' }

    L 'SMOKE'
    $pyexe = Join-Path $py 'python.exe'
    $x = Run $pyexe '-c "import fastapi, uvicorn, asyncpg, onnxruntime, cv2, rapidocr, numpy, playwright, prometheus_client, resource, fcntl; print(numpy.__version__, onnxruntime.__version__)"' $py 'imports'; if ($x -ne 0) { throw "imports $x" }
    L ('SMOKE_IMPORTS ' + (Get-Content (Join-Path $Logs 'native-runtime-imports-out.txt') -Raw).Trim())
    $lockTest = Join-Path $WorkRoot 'locktest.py'
    @'
import errno, fcntl, os, sys, tempfile
p = os.path.join(tempfile.gettempdir(), "xdai-flock-test.lock")
a = os.open(p, os.O_CREAT | os.O_RDWR, 0o600); b = os.open(p, os.O_RDWR)
fcntl.flock(a, fcntl.LOCK_EX | fcntl.LOCK_NB)
try:
    fcntl.flock(b, fcntl.LOCK_EX | fcntl.LOCK_NB); sys.exit("second lock unexpectedly succeeded")
except OSError as e:
    assert e.errno == errno.EACCES, e
fcntl.flock(a, fcntl.LOCK_UN); fcntl.flock(b, fcntl.LOCK_EX | fcntl.LOCK_NB); fcntl.flock(b, fcntl.LOCK_UN)
print("flock ok")
'@ | Set-Content -LiteralPath $lockTest -Encoding ASCII
    $x = Run $pyexe "`"$lockTest`"" $WorkRoot 'flock'; if ($x -ne 0) { throw "flock smoke $x" }
    $pwTest = Join-Path $WorkRoot 'pwtest.py'
    @'
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.launch(args=["--disable-partial-raster"])
    page = b.new_page(); page.set_content("<p style='font:20px sans-serif'>XDisplay</p>")
    print("playwright ok", len(page.screenshot()), b.version); b.close()
'@ | Set-Content -LiteralPath $pwTest -Encoding ASCII
    $env:PLAYWRIGHT_BROWSERS_PATH = Join-Path $OutRoot 'browsers'
    $x = Run $pyexe "`"$pwTest`"" $WorkRoot 'playwright'; if ($x -ne 0) { throw "playwright smoke $x" }
    L ('SMOKE_PLAYWRIGHT ' + (Get-Content (Join-Path $Logs 'native-runtime-playwright-out.txt') -Raw).Trim())
    $scratch = Join-Path $WorkRoot 'pgdata'
    $x = Run (Join-Path $pg 'bin\pg_ctl.exe') "-D `"$scratch`" init -o `"-U postgres -A trust -E UTF8 --locale=C`"" $WorkRoot 'initdb'; if ($x -ne 0) { throw "initdb $x" }
    Start-Process -FilePath (Join-Path $pg 'bin\pg_ctl.exe') -ArgumentList "-D `"$scratch`" -o `"-p 55499 -h 127.0.0.1`" -l `"$WorkRoot\pg.log`" start" -WindowStyle Hidden
    $ready = $false; for ($i = 0; $i -lt 60; $i++) { Start-Sleep 2; if ((Run (Join-Path $pg 'bin\pg_isready.exe') '-h 127.0.0.1 -p 55499' $WorkRoot 'isready') -eq 0) { $ready = $true; break } }
    if (-not $ready) { throw 'scratch postgres not ready' }
    $x = Run (Join-Path $pg 'bin\psql.exe') "-h 127.0.0.1 -p 55499 -U postgres -d postgres -v ON_ERROR_STOP=1 -t -A -c `"CREATE EXTENSION vector; SELECT extversion FROM pg_extension WHERE extname='vector';`"" $WorkRoot 'pgvector'
    Start-Process -FilePath (Join-Path $pg 'bin\pg_ctl.exe') -ArgumentList "-D `"$scratch`" stop -m fast" -WindowStyle Hidden; Start-Sleep 5
    if ($x -ne 0) { throw "pgvector smoke $x" }
    L ('SMOKE_PGVECTOR ' + ((Get-Content (Join-Path $Logs 'native-runtime-pgvector-out.txt')) -join ' '))

    L 'MANIFEST'
    # macOS tar leaves AppleDouble '._*' entries in kit archives; they are not runtime files
    # (a '._.' name has a trailing dot that Win32 strips, so delete through the \\?\ namespace)
    Get-ChildItem -LiteralPath $OutRoot -Recurse -Force -File | Where-Object { $_.Name -like '._*' } | ForEach-Object { [System.IO.File]::Delete('\\?\' + $_.FullName) }
    Get-ChildItem -LiteralPath $OutRoot -Recurse -Directory -Filter '__pycache__' | ForEach-Object { cmd /c "rmdir /s /q `"$($_.FullName)`"" }
    $rows = New-Object System.Collections.Generic.List[string]; $bytes = [long]0
    $files = Get-ChildItem -LiteralPath $OutRoot -Recurse -File | Sort-Object { $_.FullName.Substring($OutRoot.Length + 1).Replace('\', '/') } -Culture ([cultureinfo]::InvariantCulture)
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($OutRoot.Length + 1).Replace('\', '/')
        $rows.Add($rel + ':' + (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()); $bytes += $f.Length
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $treeSha = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($rows -join "`n") + "`n")))).Replace('-', '').ToLowerInvariant()
    $manifest = [ordered]@{
        schema = 'xdisplayai.native-runtime/1'; generatedAtUtc = (Get-Date).ToUniversalTime().ToString('o')
        components = $kitManifest.components; kitManifestSha256 = (Get-FileHash -LiteralPath (Join-Path $kit 'kit-manifest.json') -Algorithm SHA256).Hash.ToLowerInvariant()
        fileCount = $files.Count; totalBytes = $bytes; treeSha256 = $treeSha
        layout = [ordered]@{ python = 'python/python.exe'; pgsql = 'pgsql/bin'; browsers = 'browsers'; winsw = 'winsw/WinSW-x64.exe'; ocrModels = 'ocr-models' }
    }
    ($manifest | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $OutRoot 'native-runtime.json') -Encoding UTF8
    L ("MANIFEST files=$($files.Count) bytes=$bytes tree=$treeSha")
    L 'DONE'
} catch { L ('FAIL ' + $_); exit 1 }
