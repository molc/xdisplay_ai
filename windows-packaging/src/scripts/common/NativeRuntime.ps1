# Native backend runtime (no Docker/WSL): embedded Python + portable PostgreSQL/pgvector + WinSW services.
# Dot-sourced by Common.ps1. Pure helpers (no system calls) come first and are unit-tested in tests/Test-NativeRuntime.ps1.

function Get-NativeServiceNames {
    return [pscustomobject]@{
        Postgres = 'XDisplayAI-PostgreSQL'
        Embedding = 'XDisplayAI-Embedding'
        Backend = 'XDisplayAI-Backend'
    }
}

function Get-NativeEmbeddingPort {
    # scripts/embedding_http_service.py binds 0.0.0.0:8090 unconditionally (backend-line ticket: make it configurable).
    return 8090
}

function Get-NativeDefaultPostgresPort {
    return 55432
}

function ConvertTo-NativeEnvPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return $Path.Replace('\', '/')
}

function Get-NativeBackendEnvForceEntries {
    param(
        [Parameter(Mandatory = $true)][string]$AppDataRoot,
        [Parameter(Mandatory = $true)][int]$PostgresPort,
        [Parameter(Mandatory = $true)][int]$AppPort
    )

    $data = ConvertTo-NativeEnvPath -Path $AppDataRoot.TrimEnd('\', '/')
    $entries = [ordered]@{}
    # Infrastructure only. Behaviour (models, prompts, timeouts) stays on the backend code defaults, exactly as in the
    # Docker package. Every /data/* default of app/config.py is redirected so nothing lands in C:\data.
    $entries['XDISPLAY_AI_STORE_BACKEND'] = 'memory'
    $entries['XDISPLAY_AI_PG_DSN'] = "postgresql://postgres:postgres@127.0.0.1:$PostgresPort/ai_orchestration"
    $entries['XDISPLAY_AI_EMBEDDING_WORKER_URL'] = "http://127.0.0.1:$(Get-NativeEmbeddingPort)"
    $entries['XDISPLAY_AI_SERVER_BASE_URL'] = "http://127.0.0.1:$AppPort"
    $entries['XDISPLAY_AI_LOG_DIR'] = "$data/logs"
    $entries['XDISPLAY_AI_IMAGE_GEN_OUTPUT_DIR'] = "$data/xdisplay_images"
    $entries['XDISPLAY_AI_STRICT_SKETCH_EVIDENCE_DIR'] = "$data/strict_probe/evidence"
    $entries['XDISPLAY_AI_PROVIDER_KEY_STORE_PATH'] = "$data/provider_key.json"
    $entries['XDISPLAY_AI_CONFIG_OVERRIDES_PATH'] = "$data/config_overrides.json"
    $entries['XDISPLAY_AI_AUDIT_LOG_PATH'] = "$data/config_audit.log"
    $entries['XDISPLAY_AI_BROWSER_SOLVER_STYLE_CONTRACT_DIR'] = "$data/style_contracts"
    $entries['XDISPLAY_AI_DRAFT_ARCHIVE_DIR'] = "$data/draft_archive"
    return $entries
}

function Get-NativeBackendEnvDropKeys {
    # store_backend=memory: no Redis on the native runtime.
    # TCP_MAXSEG: Windows rejects the socket option (WinError 10042), so every LLM call fails; unset = no clamp.
    return @('XDISPLAY_AI_REDIS_URL', 'XDISPLAY_AI_TCP_MAXSEG')
}

function ConvertTo-XmlText {
    param([AllowEmptyString()][string]$Value)
    return [System.Security.SecurityElement]::Escape([string]$Value)
}

function New-WinSWServiceXml {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$DisplayName,
        [Parameter(Mandatory = $true)][string]$Description,
        [Parameter(Mandatory = $true)][string]$Executable,
        [Parameter(Mandatory = $true)][string]$Arguments,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string]$LogPath,
        [System.Collections.IDictionary]$Environment = @{},
        [string[]]$DependsOn = @()
    )

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('<service>')
    $lines.Add("  <id>$(ConvertTo-XmlText $Id)</id>")
    $lines.Add("  <name>$(ConvertTo-XmlText $DisplayName)</name>")
    $lines.Add("  <description>$(ConvertTo-XmlText $Description)</description>")
    $lines.Add("  <executable>$(ConvertTo-XmlText $Executable)</executable>")
    $lines.Add("  <arguments>$(ConvertTo-XmlText $Arguments)</arguments>")
    $lines.Add("  <workingdirectory>$(ConvertTo-XmlText $WorkingDirectory)</workingdirectory>")
    foreach ($key in @($Environment.Keys | Sort-Object)) {
        $lines.Add("  <env name=`"$(ConvertTo-XmlText ([string]$key))`" value=`"$(ConvertTo-XmlText ([string]$Environment[$key]))`" />")
    }
    foreach ($dependency in $DependsOn) {
        $lines.Add("  <depend>$(ConvertTo-XmlText $dependency)</depend>")
    }
    $lines.Add('  <startmode>Automatic</startmode>')
    $lines.Add('  <onfailure action="restart" delay="10 sec" />')
    $lines.Add('  <onfailure action="restart" delay="30 sec" />')
    $lines.Add('  <onfailure action="restart" delay="60 sec" />')
    $lines.Add('  <resetfailure>1 hour</resetfailure>')
    $lines.Add('  <stoptimeout>20 sec</stoptimeout>')
    $lines.Add("  <logpath>$(ConvertTo-XmlText $LogPath)</logpath>")
    $lines.Add('  <log mode="roll-by-size"><sizeThreshold>10240</sizeThreshold><keepFiles>5</keepFiles></log>')
    $lines.Add('</service>')
    return ($lines -join "`r`n") + "`r`n"
}

function Test-NativeBackendOrigin {
    param(
        [AllowEmptyString()][string]$ListenerProcessPath,
        [Parameter(Mandatory = $true)][string]$ExpectedPythonPath,
        [AllowEmptyString()][string]$BackendServiceStatus,
        [AllowEmptyCollection()][object[]]$PortProxyEntries = @(),
        [int]$RequiredPort = 18001
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($ListenerProcessPath)) {
        $reasons.Add("127.0.0.1:$RequiredPort 没有本机监听进程")
    }
    elseif (-not [string]::Equals([System.IO.Path]::GetFullPath($ListenerProcessPath), [System.IO.Path]::GetFullPath($ExpectedPythonPath), [System.StringComparison]::OrdinalIgnoreCase)) {
        $reasons.Add("127.0.0.1:$RequiredPort 的监听进程不是本包原生运行时（$ListenerProcessPath）")
    }
    if ([string]$BackendServiceStatus -ne 'Running') {
        $reasons.Add("服务 $((Get-NativeServiceNames).Backend) 未运行（$BackendServiceStatus）")
    }
    if (Test-AppPortProxyPresent -Entries $PortProxyEntries -Port $RequiredPort) {
        $reasons.Add("存在 $RequiredPort 的 portproxy 转发")
    }
    return [pscustomobject]@{
        Ok = ($reasons.Count -eq 0)
        Reasons = @($reasons)
    }
}

function Test-NativeBackendSkipAllowed {
    param(
        [bool]$HealthReady,
        [AllowNull()]$InstallRecord,
        [AllowNull()]$PackageIdentity,
        [AllowNull()]$PromptContract
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    if (-not $HealthReady) {
        $reasons.Add('本机原生后端未就绪')
    }
    if ($null -eq $PackageIdentity -or [string]::IsNullOrWhiteSpace([string]$PackageIdentity.packageId)) {
        $reasons.Add('安装目录缺少 package-identity.json')
    }
    elseif ($null -eq $InstallRecord -or [string]$InstallRecord.packageId -ne [string]$PackageIdentity.packageId) {
        $reasons.Add('本机原生后端尚未按本包完成初始化')
    }
    if ($null -eq $PromptContract -or -not [bool]$PromptContract.Ok) {
        $reasons.Add('backend .env 不满足本包 prompt 合同')
    }
    return [pscustomobject]@{
        Ok = ($reasons.Count -eq 0)
        Reasons = @($reasons)
    }
}

function Get-BackendHotUpdateBlockers {
    # Swapping the backend source and restarting the services is enough unless the change needs the installer:
    # different Python dependencies, a new SQL migration, or a font the browser solver needs as a system font.
    param(
        [Parameter(Mandatory = $true)][string]$NewSource,
        [Parameter(Mandatory = $true)][string]$CurrentSource,
        [Parameter(Mandatory = $true)][string]$InstalledMigrationsDir,
        [Parameter(Mandatory = $true)][string]$SystemFontsDir
    )

    $reasons = New-Object System.Collections.Generic.List[string]
    foreach ($file in @('pyproject.toml', 'uv.lock')) {
        $hashes = foreach ($root in @($NewSource, $CurrentSource)) {
            $path = Join-Path $root $file
            if (Test-Path -LiteralPath $path -PathType Leaf) { (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash } else { 'missing' }
        }
        if ($hashes[0] -ne $hashes[1]) { $reasons.Add("$file 变了（Python 依赖可能变化）") }
    }
    $installed = @(Get-ChildItem -LiteralPath $InstalledMigrationsDir -Filter '*.sql' -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    foreach ($migration in @(Get-ChildItem -LiteralPath (Join-Path $NewSource 'db\migrations') -Filter '*.sql' -File -ErrorAction SilentlyContinue)) {
        if ($installed -notcontains $migration.Name) { $reasons.Add("新的数据库迁移 $($migration.Name)") }
    }
    foreach ($font in @(Get-ChildItem -LiteralPath (Join-Path $NewSource 'data\fonts') -File -ErrorAction SilentlyContinue | Where-Object { @('.ttf', '.otf') -contains $_.Extension.ToLowerInvariant() })) {
        $system = Join-Path $SystemFontsDir $font.Name
        if (-not (Test-Path -LiteralPath $system -PathType Leaf) -or (Get-Item -LiteralPath $system).Length -ne $font.Length) {
            $reasons.Add("字体 $($font.Name) 还不是系统字体或已变化")
        }
    }
    return $reasons.ToArray()
}

# ---- system helpers -------------------------------------------------------------------------------------------

function Get-PackageRuntimeMode {
    $metadata = Get-BundleMetadata
    $mode = ''
    if ($null -ne $metadata.runtime -and $metadata.runtime.PSObject.Properties.Name -contains 'mode') {
        $mode = [string]$metadata.runtime.mode
    }
    if ([string]::IsNullOrWhiteSpace($mode)) {
        return 'docker'
    }
    return $mode.ToLowerInvariant()
}

function Test-NativeRuntimeMode {
    return ((Get-PackageRuntimeMode) -eq 'native')
}

function Test-NativeAsciiPath {
    param([string]$Path)
    return $Path -match '^[\x20-\x7E]*$'
}

function Get-NativePostgresLinkRoot {
    # PostgreSQL on Windows cannot work under a non-ASCII path (initdb: invalid byte sequence for encoding "UTF8", seen with
    # C:\测试 目录\XDisplayAI on .29, 2026-12-09), and 8.3 short names keep the Chinese characters on a Chinese system. Under
    # such a folder PostgreSQL is handed ASCII directory junctions here, pointing at the real folders (data stays where chosen).
    return Join-Path $env:ProgramData 'XDisplayAI-pg'
}

function Initialize-NativePostgresLinks {
    param([Parameter(Mandatory = $true)]$Runtime)
    foreach ($pair in @(@{ Link = (Split-Path -Path $Runtime.PgBin -Parent); Target = $Runtime.PgSqlTarget },
                        @{ Link = $Runtime.PgData; Target = $Runtime.PgDataTarget })) {
        if ($pair.Link -eq $pair.Target) { continue }
        New-Item -ItemType Directory -Force -Path $pair.Target | Out-Null
        New-Item -ItemType Directory -Force -Path (Split-Path -Path $pair.Link -Parent) | Out-Null
        $item = Get-Item -LiteralPath $pair.Link -Force -ErrorAction SilentlyContinue
        if ($null -ne $item -and [string]$item.LinkType -eq 'Junction' -and ([string]$item.Target).TrimEnd('\') -ieq $pair.Target.TrimEnd('\')) { continue }
        if ($null -ne $item) { & cmd.exe /c "rmdir `"$($pair.Link)`"" 2>&1 | Out-Null }   # a stale junction or empty folder; never recursive
        $made = & cmd.exe /c "mklink /J `"$($pair.Link)`" `"$($pair.Target)`"" 2>&1
        if ($LASTEXITCODE -ne 0) { throw "无法为本机数据库建立英文路径联接 $($pair.Link) -> $($pair.Target)：$made" }
    }
}

function Remove-NativePostgresLinks {
    $root = Get-NativePostgresLinkRoot
    if (-not (Test-Path -LiteralPath $root)) { return }
    foreach ($name in 'pgsql', 'pgdata') {
        $link = Join-Path $root $name
        if (Test-Path -LiteralPath $link) { & cmd.exe /c "rmdir `"$link`"" 2>&1 | Out-Null }   # removes the junction only
    }
    Remove-Item -LiteralPath $root -Force -ErrorAction SilentlyContinue
}

function Get-NativeRuntimeLayout {
    $installRoot = Get-InstallRoot
    $state = Get-InstallStateLayout
    $runtimeRoot = Join-Path $installRoot 'runtime'
    $names = Get-NativeServiceNames
    return [pscustomobject]@{
        RuntimeRoot = $runtimeRoot
        Python = Join-Path $runtimeRoot 'python\python.exe'
        PgSqlTarget = Join-Path $runtimeRoot 'pgsql'
        PgBin = $(if (Test-NativeAsciiPath (Join-Path $runtimeRoot 'pgsql')) { Join-Path $runtimeRoot 'pgsql\bin' } else { Join-Path (Get-NativePostgresLinkRoot) 'pgsql\bin' })
        Browsers = Join-Path $runtimeRoot 'browsers'
        WinSW = Join-Path $runtimeRoot 'winsw\WinSW-x64.exe'
        OcrModels = Join-Path $runtimeRoot 'ocr-models'
        GroundModel = Join-Path $runtimeRoot 'ground-models\lama_fp32.onnx'
        Migrations = Join-Path $runtimeRoot 'migrations'
        RuntimeManifest = Join-Path $runtimeRoot 'native-runtime.json'
        PackageIdentity = Join-Path $installRoot 'metadata\package-identity.json'
        AppDataRoot = Join-Path $state.DataRoot 'data'
        PgDataTarget = Join-Path $state.DataRoot 'pgdata'
        PgData = $(if (Test-NativeAsciiPath (Join-Path $state.DataRoot 'pgdata')) { Join-Path $state.DataRoot 'pgdata' } else { Join-Path (Get-NativePostgresLinkRoot) 'pgdata' })
        ServicesRoot = Join-Path $state.DataRoot 'services'
        ServiceLogs = Join-Path $state.LogsRoot 'services'
        InstallRecord = Join-Path $state.ConfigRoot 'native-install.json'
        DockerMigrationRecord = Join-Path $state.ConfigRoot 'docker-migration.json'
        PostgresService = $names.Postgres
        EmbeddingService = $names.Embedding
        BackendService = $names.Backend
        Database = 'ai_orchestration'
    }
}

function Read-OptionalJsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    try {
        return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json)
    }
    catch {
        return $null
    }
}

function Get-NativePromptContract {
    $layout = Get-InstallStateLayout
    $entries = $null
    if (Test-Path -LiteralPath $layout.BackendEnvFile -PathType Leaf) {
        $entries = Read-EnvFile -Path $layout.BackendEnvFile
    }
    return Test-BackendPromptContractFromEnvEntries -Entries $entries
}

function Get-NativeBackendOriginFacts {
    param([int]$RequiredPort = 18001)

    $listenerPath = ''
    try {
        $listener = Get-NetTCPConnection -LocalPort $RequiredPort -State Listen -ErrorAction Stop | Select-Object -First 1
        if ($null -ne $listener) {
            $process = Get-Process -Id $listener.OwningProcess -ErrorAction SilentlyContinue
            if ($null -ne $process) {
                $listenerPath = [string]$process.Path
            }
        }
    }
    catch {
        $listenerPath = ''
    }
    $serviceStatus = ''
    $service = Get-Service -Name (Get-NativeServiceNames).Backend -ErrorAction SilentlyContinue
    if ($null -ne $service) {
        $serviceStatus = [string]$service.Status
    }
    $proxyLines = @()
    try { $proxyLines = @(& netsh.exe interface portproxy show all 2>$null) } catch { $proxyLines = @() }
    return [pscustomobject]@{
        ListenerProcessPath = $listenerPath
        BackendServiceStatus = $serviceStatus
        PortProxyEntries = @(ConvertTo-PortProxyListenEntries -Lines $proxyLines)
    }
}
