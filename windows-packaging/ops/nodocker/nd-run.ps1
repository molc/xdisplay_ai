# Feasibility: run the s70 backend natively on Windows (no Docker/WSL). Builder VM, detached; status in T:\logs\nd-status.txt
$ProgressPreference='SilentlyContinue'
$log='T:\logs\nd-status.txt'; function L($s){Add-Content $log ((Get-Date -Format o)+' '+$s)}
function Run($exe,$argList,$cwd,$tag){ $sp=@{FilePath=$exe;WorkingDirectory=$cwd;NoNewWindow=$true;Wait=$true;PassThru=$true;RedirectStandardOutput="T:\logs\nd-$tag-out.txt";RedirectStandardError="T:\logs\nd-$tag-err.txt"}; if($argList){$sp.ArgumentList=$argList}; return (Start-Process @sp).ExitCode }
function Get($name){ & curl.exe --noproxy '*' -fsL -o "$kit\$name" "http://172.19.103.18:18049/nd/$name"; if($LASTEXITCODE -ne 0){throw "download $name"} }
try {
Set-Content $log 'START'
$root='T:\work\nd'; $kit="$root\kit"; $pg="$root\pgsql"; $py="$root\py"; $app="$root\app"; $data="$root\data"
if(Test-Path "$pg\bin\pg_ctl.exe"){ Start-Process -FilePath "$pg\bin\pg_ctl.exe" -ArgumentList "-D `"$root\pgdata`" stop -m fast" -WindowStyle Hidden -ErrorAction SilentlyContinue; Start-Sleep 5 }; Get-Process postgres -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Get-Process python,uvicorn -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$root*" } | Stop-Process -Force -ErrorAction SilentlyContinue
foreach($d in "$root\pgdata",$data,$app){ if(Test-Path $d){Remove-Item $d -Recurse -Force} }; New-Item $kit,$data\logs,$data\xdisplay_images,$data\strict_probe\evidence -ItemType Directory -Force | Out-Null   # resumable: kit/py/pgsql are kept
L 'DOWNLOAD'
if(-not (Test-Path "$kit\wheels.tar.gz")){ foreach($n in 'python-3.11.9-embed-amd64.zip','get-pip.py','postgresql-15.13-1-windows-x64-binaries.zip','vector.v0.8.6-pg15.zip','ocr-models.tar.gz','wheels.tar.gz','req-win.txt'){ Get $n } }
L 'PYTHON'
if(-not (Test-Path "$py\Lib\site-packages\uvicorn")){
New-Item $py -ItemType Directory -Force | Out-Null; & tar.exe -xf "$kit\python-3.11.9-embed-amd64.zip" -C $py
$pth=Get-ChildItem $py -Filter 'python311._pth' | Select-Object -First 1; (Get-Content $pth.FullName) -replace '^#import site','import site' | Set-Content $pth.FullName -Encoding ASCII
New-Item "$kit\wheels" -ItemType Directory -Force | Out-Null; & tar.exe -xzf "$kit\wheels.tar.gz" -C "$kit\wheels"
$x=Run "$py\python.exe" "`"$kit\get-pip.py`" --no-index --find-links `"$kit\wheels`" --no-warn-script-location" $py 'getpip'; if($x -ne 0){throw "get-pip $x"}   # offline: pip/setuptools/wheel wheels ship in the kit
$x=Run "$py\python.exe" "-m pip install --no-index --no-cache-dir --no-warn-script-location --find-links `"$kit\wheels`" -r `"$kit\req-win.txt`"" $py 'pip'; if($x -ne 0){throw "pip install $x"}
L ("PIP_OK " + (Get-Content "T:\logs\nd-pip-out.txt" | Select-Object -Last 1))
} else { L 'PYTHON_REUSED' }
L 'POSTGRES'
if(-not (Test-Path "$pg\bin\pg_ctl.exe")){ & tar.exe -xf "$kit\postgresql-15.13-1-windows-x64-binaries.zip" -C $root }     # yields $root\pgsql (25 min on the VM, keep it)
if(-not (Test-Path "$pg\lib\vector.dll")){ & tar.exe -xf "$kit\vector.v0.8.6-pg15.zip" -C $pg }
if(-not (Test-Path "$pg\lib\vector.dll")){throw 'pgvector dll missing'}
$x=Run "$pg\bin\pg_ctl.exe" "-D `"$root\pgdata`" init -o `"-U postgres -A trust -E UTF8 --locale=C`"" $root 'initdb'; if($x -ne 0){throw "initdb $x"}   # pg_ctl drops admin rights for initdb/postgres
Start-Process -FilePath "$pg\bin\pg_ctl.exe" -ArgumentList "-D `"$root\pgdata`" -o `"-p 55434 -h 127.0.0.1`" -l `"$data\logs\postgres.log`" start" -WorkingDirectory $root -WindowStyle Hidden   # never -Wait on pg_ctl: Windows PowerShell waits for the whole tree (the server)
$ready=$false; for($i=0;$i -lt 60;$i++){ Start-Sleep 2; if((Run "$pg\bin\pg_isready.exe" "-h 127.0.0.1 -p 55434" $root 'isready') -eq 0){ $ready=$true; break } }; if(-not $ready){throw 'postgres not ready after 120 s'}
$x=Run "$pg\bin\createdb.exe" "-h 127.0.0.1 -p 55434 -U postgres ai_orchestration" $root 'createdb'; if($x -ne 0){throw "createdb $x"}
$x=Run "$pg\bin\psql.exe" "-h 127.0.0.1 -p 55434 -U postgres -d ai_orchestration -v ON_ERROR_STOP=1 -c `"CREATE EXTENSION IF NOT EXISTS vector; SELECT extversion FROM pg_extension WHERE extname='vector';`"" $root 'ext'; if($x -ne 0){throw "pgvector ext $x"}
L ("PGVECTOR_OK " + ((Get-Content T:\logs\nd-ext-out.txt) -join ' '))
L 'MIGRATIONS'
$x=Run "$pg\bin\psql.exe" "-h 127.0.0.1 -p 55434 -U postgres -d ai_orchestration -v ON_ERROR_STOP=1 -c `"CREATE TABLE IF NOT EXISTS offline_migration_history (migration_name TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW());`"" $root 'mig0'; if($x -ne 0){throw "history table $x"}
foreach($m in Get-ChildItem 'T:\source-e2e27dd8\windows-packaging\inputs\backend\migrations' -Filter *.sql | Where-Object { $_.Name -notlike '._*' } | Sort-Object Name){   # the inputs tree carries macOS AppleDouble ._*.sql files
  $x=Run "$pg\bin\psql.exe" "-h 127.0.0.1 -p 55434 -U postgres -d ai_orchestration -v ON_ERROR_STOP=1 -f `"$($m.FullName)`"" $root ("mig-"+$m.BaseName); if($x -ne 0){throw "migration $($m.Name) $x"}
  $x=Run "$pg\bin\psql.exe" "-h 127.0.0.1 -p 55434 -U postgres -d ai_orchestration -v ON_ERROR_STOP=1 -c `"INSERT INTO offline_migration_history (migration_name) VALUES ('$($m.Name)') ON CONFLICT DO NOTHING;`"" $root 'migmark'
  L ("MIGRATED " + $m.Name)
}
L 'APP'
# Packaging-layer shims for the two POSIX-only imports (feasibility only; the backend line owns the real Windows branches)
$sp="$py\Lib\site-packages"
@"
# Windows stand-in for the POSIX 'resource' module (xdisplay packaging shim). setrlimit is a no-op.
RLIMIT_AS = 9
RLIM_INFINITY = -1
def getrlimit(res): return (RLIM_INFINITY, RLIM_INFINITY)
def setrlimit(res, limits): return None
def getpagesize(): return 4096
RUSAGE_SELF = 0
class _Usage: ru_maxrss = 0; ru_utime = 0.0; ru_stime = 0.0
def getrusage(who): return _Usage()
"@ | Set-Content "$sp\resource.py" -Encoding ASCII
@"
# Windows stand-in for the POSIX 'fcntl' module (xdisplay packaging shim). flock is a no-op; use msvcrt.locking for a real lock.
LOCK_SH = 1; LOCK_EX = 2; LOCK_NB = 4; LOCK_UN = 8
def flock(fd, operation): return None
def fcntl(fd, cmd, arg=0): return 0
"@ | Set-Content "$sp\fcntl.py" -Encoding ASCII
& robocopy.exe 'T:\source-e2e27dd8\windows-packaging\inputs\backend\source' $app /E /NFL /NDL /NJH /NJS /XD .git | Out-Null
New-Item 'T:\opt\strict-ocr\models' -ItemType Directory -Force | Out-Null; & tar.exe -xzf "$kit\ocr-models.tar.gz" -C 'T:\opt\strict-ocr\models'   # app code hardcodes /opt/strict-ocr/models (drive-relative on Windows => T:\opt\... when cwd is on T:)
@"
XDISPLAY_AI_ENVIRONMENT=dev
XDISPLAY_AI_LOG_LEVEL=DEBUG
XDISPLAY_AI_STORE_BACKEND=memory
XDISPLAY_AI_PG_DSN=postgresql://postgres:postgres@127.0.0.1:55434/ai_orchestration
XDISPLAY_AI_EMBEDDING_WORKER_URL=http://127.0.0.1:8090
XDISPLAY_AI_SERVER_BASE_URL=http://127.0.0.1:18001
XDISPLAY_AI_LLM_PROVIDER=openai_compatible
XDISPLAY_AI_LLM_BASE_URL=https://openrouter.ai/api/v1
XDISPLAY_AI_TCP_MAXSEG=1167
XDISPLAY_AI_STRICT_SKETCH_EVIDENCE_DIR=T:/work/nd/data/strict_probe/evidence
XDISPLAY_AI_STRICT_DESIGN_ASSEMBLY_BINDING_ENABLED=true
XDISPLAY_AI_STRICT_VISION_UPSTREAM=bailian
XDISPLAY_AI_LOG_DIR=T:/work/nd/data/logs
XDISPLAY_AI_IMAGE_GEN_OUTPUT_DIR=T:/work/nd/data/xdisplay_images
"@ | Set-Content "$app\.env" -Encoding ASCII
Start-Process -FilePath "$py\python.exe" -ArgumentList "scripts\embedding_http_service.py" -WorkingDirectory $app -WindowStyle Hidden -RedirectStandardOutput "$data\logs\embedding-out.txt" -RedirectStandardError "$data\logs\embedding-err.txt"
Start-Process -FilePath "$py\python.exe" -ArgumentList "-m uvicorn app.main:app --host 127.0.0.1 --port 18001" -WorkingDirectory $app -WindowStyle Hidden -RedirectStandardOutput "$data\logs\app-out.txt" -RedirectStandardError "$data\logs\app-err.txt"
L 'WAIT_HEALTH'
$ok=$false
for($i=0;$i -lt 60;$i++){ Start-Sleep 3; try { $r=Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:18001/healthz' -TimeoutSec 5; if($r.StatusCode -eq 200){ L ("HEALTHZ 200 " + $r.Content.Substring(0,[Math]::Min(300,$r.Content.Length))); $ok=$true; break } } catch { } }
if(-not $ok){ L 'HEALTHZ_TIMEOUT'; Get-Content "$data\logs\app-err.txt" -Tail 25 -ErrorAction SilentlyContinue | ForEach-Object { L ("app-err: " + $_.Substring(0,[Math]::Min(300,$_.Length))) }; throw 'healthz' }
try { $r=Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:18001/api/v1/assistant/health' -TimeoutSec 10; L ("ASSISTANT_HEALTH " + $r.StatusCode + " " + $r.Content.Substring(0,[Math]::Min(400,$r.Content.Length))) } catch { L ("ASSISTANT_HEALTH_ERR " + $_.Exception.Message) }
try { $r=Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:8090/healthz' -TimeoutSec 5; L ("EMBED " + $r.StatusCode) } catch { L ("EMBED_ERR " + $_.Exception.Message) }
L ("APP_PIDS " + ((Get-Process python -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$py*" } | ForEach-Object { $_.Id }) -join ','))
L 'DONE'
}catch{L ('FAIL '+$_);exit 1}
