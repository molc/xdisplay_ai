param(
    [string]$PackagingRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-True {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) { throw $Message }
}

. (Join-Path $PackagingRoot 'src\scripts\common\InstallerCorrectness.ps1')
. (Join-Path $PackagingRoot 'src\scripts\common\NativeRuntime.ps1')

# --- backend .env infrastructure keys for the native runtime ---
$force = Get-NativeBackendEnvForceEntries -AppDataRoot 'C:\ProgramData\XDisplayAI\data' -PostgresPort 55433 -AppPort 18001
Assert-True -Condition ($force['XDISPLAY_AI_STORE_BACKEND'] -eq 'memory') -Message 'native runtime has no Redis: store_backend must be memory.'
Assert-True -Condition ($force['XDISPLAY_AI_PG_DSN'] -eq 'postgresql://postgres:postgres@127.0.0.1:55433/ai_orchestration') -Message 'PG DSN must use 127.0.0.1 and the selected port.'
Assert-True -Condition ($force['XDISPLAY_AI_EMBEDDING_WORKER_URL'] -eq 'http://127.0.0.1:8090') -Message 'embedding worker URL must point at the local 8090 worker.'
Assert-True -Condition ($force['XDISPLAY_AI_PROVIDER_KEY_STORE_PATH'] -eq 'C:/ProgramData/XDisplayAI/data/provider_key.json') -Message 'provider key store must live under the data root, not C:\data.'
foreach ($key in @($force.Keys)) {
    Assert-True -Condition (-not ([string]$force[$key]).StartsWith('/')) -Message "native .env value for $key must not be a POSIX absolute path: $($force[$key])"
    Assert-True -Condition ($key -notin @(Get-RetiredBackendEnvKeys)) -Message "native .env must not force a retired key: $key"
}
foreach ($dataKey in 'XDISPLAY_AI_CONFIG_OVERRIDES_PATH', 'XDISPLAY_AI_AUDIT_LOG_PATH', 'XDISPLAY_AI_BROWSER_SOLVER_STYLE_CONTRACT_DIR', 'XDISPLAY_AI_DRAFT_ARCHIVE_DIR', 'XDISPLAY_AI_LOG_DIR', 'XDISPLAY_AI_IMAGE_GEN_OUTPUT_DIR', 'XDISPLAY_AI_STRICT_SKETCH_EVIDENCE_DIR') {
    Assert-True -Condition ($force.Contains($dataKey)) -Message "every /data default of app/config.py must be redirected: $dataKey"
}
Assert-True -Condition ((Get-NativeBackendEnvDropKeys) -contains 'XDISPLAY_AI_REDIS_URL') -Message 'the Docker REDIS_URL must be dropped on the native runtime.'

# upgrade from the Docker .env: LLM settings survive, container hostnames are replaced
$dockerEnv = [ordered]@{
    XDISPLAY_AI_LLM_BASE_URL = 'https://dashscope.aliyuncs.com/compatible-mode/v1'
    XDISPLAY_AI_REDIS_URL = 'redis://redis:6379/0'
    XDISPLAY_AI_TCP_MAXSEG = '1167'
    XDISPLAY_AI_PG_DSN = 'postgresql://postgres:postgres@postgres:5432/ai_orchestration'
    XDISPLAY_AI_LOG_DIR = '/data/logs'
}
$merged = Merge-EnvEntries -Defaults $dockerEnv -Existing @{} -ForceEntries $force -DropKeys @(@(Get-RetiredBackendEnvKeys) + @(Get-NativeBackendEnvDropKeys))
Assert-True -Condition ($merged['XDISPLAY_AI_LLM_BASE_URL'] -eq 'https://dashscope.aliyuncs.com/compatible-mode/v1') -Message 'customer LLM base URL must survive the Docker -> native .env rewrite.'
Assert-True -Condition (-not $merged.Contains('XDISPLAY_AI_REDIS_URL')) -Message 'REDIS_URL must be gone after the native rewrite.'
Assert-True -Condition (-not $merged.Contains('XDISPLAY_AI_TCP_MAXSEG')) -Message 'TCP_MAXSEG must be gone on Windows (setsockopt WinError 10042).'
Assert-True -Condition ($merged['XDISPLAY_AI_PG_DSN'] -like '*@127.0.0.1:55433/*') -Message 'container hostname postgres:5432 must be replaced.'
Assert-True -Condition ($merged['XDISPLAY_AI_LOG_DIR'] -eq 'C:/ProgramData/XDisplayAI/data/logs') -Message '/data/logs must be replaced.'

# --- WinSW service definition ---
$xml = New-WinSWServiceXml -Id 'XDisplayAI-Backend' -DisplayName 'XDisplay AI Backend' -Description 'a & b' `
    -Executable 'C:\Program Files\XDisplayAI\runtime\python\python.exe' -Arguments '-m uvicorn app.main:app --host 127.0.0.1 --port 18001' `
    -WorkingDirectory 'C:\ProgramData\XDisplayAI\workspace\backend' -LogPath 'C:\ProgramData\XDisplayAI\logs\services' `
    -Environment ([ordered]@{ PLAYWRIGHT_BROWSERS_PATH = 'C:\Program Files\XDisplayAI\runtime\browsers' }) -DependsOn @('XDisplayAI-PostgreSQL', 'XDisplayAI-Embedding')
$doc = [xml]$xml
Assert-True -Condition ($doc.service.id -eq 'XDisplayAI-Backend') -Message 'WinSW xml must carry the service id.'
Assert-True -Condition ($doc.service.description -eq 'a & b') -Message 'WinSW xml values must be XML-escaped.'
Assert-True -Condition (@($doc.service.depend).Count -eq 2) -Message 'backend service must depend on PostgreSQL and the embedding worker.'
Assert-True -Condition ($doc.service.startmode -eq 'Automatic') -Message 'native services must start automatically after a reboot.'
Assert-True -Condition (@($doc.service.onfailure).Count -ge 1) -Message 'native services must restart on failure.'
Assert-True -Condition ($doc.service.env.name -eq 'PLAYWRIGHT_BROWSERS_PATH') -Message 'backend service must point Playwright at the bundled Chromium.'
Assert-True -Condition ($doc.service.arguments -like '*--host 127.0.0.1 --port 18001*') -Message 'backend must listen on loopback 18001 only.'

# --- origin and health-only skip ---
$python = 'C:\Program Files\XDisplayAI\runtime\python\python.exe'
$ok = Test-NativeBackendOrigin -ListenerProcessPath $python -ExpectedPythonPath $python -BackendServiceStatus 'Running' -PortProxyEntries @() -RequiredPort 18001
Assert-True -Condition $ok.Ok -Message ('native origin must accept our python on 18001: ' + ($ok.Reasons -join '; '))
$docker = Test-NativeBackendOrigin -ListenerProcessPath 'C:\Program Files\Docker\Docker\resources\com.docker.backend.exe' -ExpectedPythonPath $python -BackendServiceStatus '' -PortProxyEntries @() -RequiredPort 18001
Assert-True -Condition (-not $docker.Ok) -Message 'an old Docker backend on 18001 must not pass the native origin check.'
$proxy = Test-NativeBackendOrigin -ListenerProcessPath $python -ExpectedPythonPath $python -BackendServiceStatus 'Running' -PortProxyEntries @([pscustomobject]@{ ListenAddress = '127.0.0.1'; ListenPort = 18001 }) -RequiredPort 18001
Assert-True -Condition (-not $proxy.Ok) -Message 'a portproxy on 18001 must fail the native origin check.'

$identity = [pscustomobject]@{ packageId = 'p-2' }
$prompt = [pscustomobject]@{ Ok = $true; Reasons = @() }
Assert-True -Condition (Test-NativeBackendSkipAllowed -HealthReady $true -InstallRecord ([pscustomobject]@{ packageId = 'p-2' }) -PackageIdentity $identity -PromptContract $prompt).Ok -Message 'same package, healthy, prompt ok: health-only skip.'
Assert-True -Condition (-not (Test-NativeBackendSkipAllowed -HealthReady $true -InstallRecord ([pscustomobject]@{ packageId = 'p-1' }) -PackageIdentity $identity -PromptContract $prompt).Ok) -Message 'a newer package must re-run the install even when healthy.'
Assert-True -Condition (-not (Test-NativeBackendSkipAllowed -HealthReady $true -InstallRecord $null -PackageIdentity $identity -PromptContract $prompt).Ok) -Message 'no install record: must install.'
Assert-True -Condition (-not (Test-NativeBackendSkipAllowed -HealthReady $false -InstallRecord ([pscustomobject]@{ packageId = 'p-2' }) -PackageIdentity $identity -PromptContract $prompt).Ok) -Message 'unhealthy: must not skip.'

# --- required inputs and acceptance evidence per runtime mode ---
$nativeInputs = @(Get-RequiredOfflineInputRelativePaths -RuntimeMode native)
Assert-True -Condition ($nativeInputs -contains 'prerequisites/vcredist/VC_redist.x64.exe') -Message 'native package still needs the VC++ runtime (PostgreSQL).'
Assert-True -Condition (-not ($nativeInputs | Where-Object { $_ -match 'docker|wsl|backend/images' })) -Message 'native package must not require Docker Desktop, WSL or image tars.'
Assert-True -Condition (@(Get-RequiredOfflineInputRelativePaths).Count -eq 7) -Message 'docker input list must stay unchanged by default.'

$nativeEvidence = [pscustomobject]@{
    runtimeMode = 'native'
    freshOfflineRebootResume = [pscustomobject]@{ status = 'pass'; localBackend = $true; services = 3; appPort = 18001; origin = 'local' }
    oldVersionPreservation = [pscustomobject]@{ status = 'pass'; configSentinel = $true; projects = $true; dbPreserved = $true }
}
$accepted = Test-WindowsAcceptanceEvidence -Evidence $nativeEvidence
Assert-True -Condition $accepted.Ok -Message ('native evidence must pass: ' + ($accepted.Failures -join '; '))
$nativeEvidence.freshOfflineRebootResume.services = 2
Assert-True -Condition (-not (Test-WindowsAcceptanceEvidence -Evidence $nativeEvidence).Ok) -Message 'native evidence with a missing service must fail.'

# --- packaging layout ---
$bundle = Get-Content -LiteralPath (Join-Path $PackagingRoot 'manifests\bundle.json') -Raw | ConvertFrom-Json
Assert-True -Condition ($bundle.runtime.mode -in @('native', 'docker')) -Message 'bundle.json runtime.mode must be native or docker.'
$bundleWxs = Get-Content -LiteralPath (Join-Path $PackagingRoot 'src\wix\bundle\Bundle.wxs') -Raw
Assert-True -Condition ($bundleWxs -match '<\?if \$\(var\.RuntimeMode\) = "docker" \?>') -Message 'Bundle.wxs must only chain Docker Desktop / WSL in the docker runtime.'
$productWxs = Get-Content -LiteralPath (Join-Path $PackagingRoot 'src\wix\msi\Product.wxs') -Raw
Assert-True -Condition ($productWxs -match 'StopNativeServices" Before="InstallValidate"') -Message 'MSI must stop native services before file costing (no files-in-use reboot on upgrade).'
Assert-True -Condition ($productWxs -match 'RemoveNativeServicesOnUninstall".*NOT UPGRADINGPRODUCTCODE') -Message 'MSI uninstall (not a major-upgrade removal) must delete the native services.'
foreach ($shim in 'fcntl.py', 'resource.py') {
    Assert-True -Condition (Test-Path -LiteralPath (Join-Path $PackagingRoot "src\runtime-native\compat\$shim")) -Message "compat module $shim must be versioned in the packaging repo."
}

# Backend hot update (Update-BackendSource.ps1 on the native runtime): only a pure source change may skip the installer.
$hotRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('xdai-hot-' + [guid]::NewGuid().ToString('N'))
try {
    $new = Join-Path $hotRoot 'new'; $current = Join-Path $hotRoot 'current'; $migrations = Join-Path $hotRoot 'migrations'; $fonts = Join-Path $hotRoot 'fonts'
    foreach ($dir in @("$new\db\migrations", "$new\data\fonts", $current, $migrations, $fonts)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    foreach ($root in @($new, $current)) { Set-Content -LiteralPath "$root\pyproject.toml" -Value 'deps-a'; Set-Content -LiteralPath "$root\uv.lock" -Value 'lock-a' }
    Set-Content -LiteralPath "$new\db\migrations\0001_init.sql" -Value 'select 1;'; Set-Content -LiteralPath "$migrations\0001_init.sql" -Value 'select 1;'
    Set-Content -LiteralPath "$new\data\fonts\Face.ttf" -Value 'font-bytes'; Copy-Item -LiteralPath "$new\data\fonts\Face.ttf" -Destination "$fonts\Face.ttf"
    $call = @{ NewSource = $new; CurrentSource = $current; InstalledMigrationsDir = $migrations; SystemFontsDir = $fonts }
    Assert-True -Condition (@(Get-BackendHotUpdateBlockers @call).Count -eq 0) -Message 'a pure source change must be hot-updatable.'
    Set-Content -LiteralPath "$new\uv.lock" -Value 'lock-b'
    Assert-True -Condition ((@(Get-BackendHotUpdateBlockers @call) -join ' ') -match 'uv\.lock') -Message 'changed Python dependencies must need the full package.'
    Set-Content -LiteralPath "$new\uv.lock" -Value 'lock-a'
    Set-Content -LiteralPath "$new\db\migrations\0004_new.sql" -Value 'select 4;'
    Assert-True -Condition ((@(Get-BackendHotUpdateBlockers @call) -join ' ') -match '0004_new\.sql') -Message 'a new SQL migration must need the full package.'
    Remove-Item -LiteralPath "$new\db\migrations\0004_new.sql"
    Set-Content -LiteralPath "$new\data\fonts\Bold.ttf" -Value 'bold-bytes'
    $fontBlockers = @(Get-BackendHotUpdateBlockers @call)
    Assert-True -Condition ($fontBlockers.Count -eq 1 -and $fontBlockers[0] -match 'Bold\.ttf') -Message 'a font that is not a system font yet must need the full package.'
}
finally {
    Remove-Item -LiteralPath $hotRoot -Recurse -Force -ErrorAction SilentlyContinue
}

# --- PostgreSQL under a non-ASCII install folder: an ASCII junction reaches the real folder ---
Assert-True -Condition (Test-NativeAsciiPath 'C:\XDAI Custom\XDisplayAI\data\pgdata') -Message 'ASCII path with a space is ASCII.'
Assert-True -Condition (-not (Test-NativeAsciiPath 'C:\测试 目录\XDisplayAI\data\pgdata')) -Message 'Chinese path is not ASCII.'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('xdai-pglink-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$unicodeTarget = Join-Path $scratch '测试 目录\pgdata'; $asciiLink = Join-Path $scratch 'links\pgdata'
$pgsqlTarget = Join-Path $scratch 'pgsql'; New-Item -ItemType Directory -Force -Path (Join-Path $pgsqlTarget 'bin') | Out-Null
try {
    $fakeRuntime = [pscustomobject]@{ PgBin = (Join-Path $pgsqlTarget 'bin'); PgSqlTarget = $pgsqlTarget; PgData = $asciiLink; PgDataTarget = $unicodeTarget }
    Initialize-NativePostgresLinks -Runtime $fakeRuntime
    Initialize-NativePostgresLinks -Runtime $fakeRuntime   # idempotent
    Set-Content -LiteralPath (Join-Path $asciiLink 'PG_VERSION') -Value '15'
    Assert-True -Condition (Test-Path -LiteralPath (Join-Path $unicodeTarget 'PG_VERSION')) -Message 'a file written through the ASCII junction must land in the chosen (non-ASCII) folder.'
    Assert-True -Condition ([string](Get-Item -LiteralPath $asciiLink -Force).LinkType -eq 'Junction') -Message 'the PostgreSQL path must be a junction.'
} finally {
    if (Test-Path -LiteralPath $asciiLink) { & cmd.exe /c "rmdir `"$asciiLink`"" | Out-Null }
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host 'PASS: Test-NativeRuntime.ps1'
exit 0
