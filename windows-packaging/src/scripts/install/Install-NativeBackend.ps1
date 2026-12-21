<#
  Native backend install/upgrade (runtime.mode = native): no Docker, no WSL, no reboot.
  PostgreSQL 15 + pgvector as service XDisplayAI-PostgreSQL (pg_ctl register), the embedding worker and the FastAPI app as
  WinSW services XDisplayAI-Embedding / XDisplayAI-Backend running the embedded Python on the synced workspace.
  Upgrading from the Docker package copies /data and the database rows out of the old compose stack first.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'Install-BackendPayload.ps1')   # dot-source: Common.ps1 + port helpers; its main body does not run

function Invoke-NativeTool {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$Arguments = @(),
        [hashtable]$Environment = @{}
    )
    $previousPreference = $ErrorActionPreference
    $saved = @{}
    try {
        $ErrorActionPreference = 'Continue'
        foreach ($key in $Environment.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, [string]$Environment[$key]) }
        $output = @(& $FilePath @Arguments 2>&1 | ForEach-Object { [string]$_ })
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output; Text = ($output -join "`n") }
    }
    finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
        $ErrorActionPreference = $previousPreference
    }
}

function Invoke-NativePsql {
    param(
        [Parameter(Mandatory = $true)]$Runtime,
        [Parameter(Mandatory = $true)][int]$Port,
        [string]$Database = 'ai_orchestration',
        [string]$Sql = '',
        [string]$File = ''
    )
    $arguments = @('-h', '127.0.0.1', '-p', [string]$Port, '-U', 'postgres', '-d', $Database, '-v', 'ON_ERROR_STOP=1', '-t', '-A', '-X')
    if ($File) { $arguments += @('-f', $File) } else { $arguments += @('-c', $Sql) }
    $result = Invoke-NativeTool -FilePath (Join-Path $Runtime.PgBin 'psql.exe') -Arguments $arguments -Environment @{ PGCLIENTENCODING = 'UTF8' }
    if ($result.ExitCode -ne 0) {
        throw "psql 失败（exit $($result.ExitCode)）：$($result.Text)"
    }
    return $result.Text.Trim()
}

function Stop-NativeServiceIfPresent {
    param([Parameter(Mandatory = $true)][string]$Name)
    $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
    if ($null -ne $service -and $service.Status -ne 'Stopped') {
        Write-Step "停止服务 $Name。"
        Stop-Service -Name $Name -Force -ErrorAction SilentlyContinue
        $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(60))
    }
}

function Wait-NativePostgresReady {
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)][int]$Port, [int]$TimeoutSeconds = 120)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $attempt = 0
    $lastError = ''
    while ((Get-Date) -lt $deadline) {
        $attempt++
        $probe = Invoke-NativeTool -FilePath (Join-Path $Runtime.PgBin 'pg_isready.exe') -Arguments @('-h', '127.0.0.1', '-p', [string]$Port, '-U', 'postgres')
        if ($probe.ExitCode -eq 0) { return }
        $lastError = $probe.Text
        Start-Sleep -Seconds 2
    }
    throw "PostgreSQL 在 $TimeoutSeconds 秒内未就绪（127.0.0.1:$Port）：$lastError"
}

function Get-RecordedNativePostgresPort {
    param([Parameter(Mandatory = $true)]$Runtime)
    $record = Read-OptionalJsonFile -Path $Runtime.InstallRecord
    if ($null -ne $record -and $record.PSObject.Properties.Name -contains 'postgresPort') {
        return [int]$record.postgresPort
    }
    return 0
}

function Select-NativePostgresPort {
    param([Parameter(Mandatory = $true)]$Runtime)
    $recorded = Get-RecordedNativePostgresPort -Runtime $Runtime
    $service = Get-Service -Name $Runtime.PostgresService -ErrorAction SilentlyContinue
    if ($recorded -gt 0 -and $null -ne $service) {
        return $recorded   # our own server owns it (it is stopped or about to be restarted with the same port)
    }
    $start = if ($recorded -gt 0) { $recorded } else { Get-NativeDefaultPostgresPort }
    return (Find-NextPublishedPort -StartPort $start -ExcludedRanges @(Get-TcpExcludedPortRanges) -ReservedPorts @((Get-RequiredAppHostPort), (Get-NativeEmbeddingPort)))
}

function Grant-NativeDirectoryAccess {
    param([Parameter(Mandatory = $true)][string]$Path)
    Ensure-Directory -Path $Path
    $userSid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    # initdb drops to a restricted token (Administrators deny-only); the user SID and SYSTEM keep explicit full control.
    $result = Invoke-NativeTool -FilePath 'icacls.exe' -Arguments @($Path, '/grant', "*S-1-5-18:(OI)(CI)F", '/grant', "*${userSid}:(OI)(CI)F", '/T', '/C', '/Q')
    if ($result.ExitCode -ne 0) { throw "icacls $Path 失败：$($result.Text)" }
}

function Initialize-NativePostgres {
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)][int]$Port)

    $created = $false
    if (-not (Test-Path -LiteralPath (Join-Path $Runtime.PgData 'PG_VERSION') -PathType Leaf)) {
        Write-Step "初始化本机 PostgreSQL 数据目录：$($Runtime.PgData)"
        if (Test-Path -LiteralPath $Runtime.PgData) {
            $leftover = @(Get-ChildItem -LiteralPath $Runtime.PgData -Force -ErrorAction SilentlyContinue)
            if ($leftover.Count -gt 0) { throw "PostgreSQL 数据目录不为空且不是有效集群：$($Runtime.PgData)。请人工检查后删除。" }
        }
        Grant-NativeDirectoryAccess -Path $Runtime.PgData
        $init = Invoke-NativeTool -FilePath (Join-Path $Runtime.PgBin 'initdb.exe') -Arguments @('-D', $Runtime.PgData, '-U', 'postgres', '-A', 'trust', '-E', 'UTF8', '--locale=C', '--no-instructions')
        if ($init.ExitCode -ne 0) { throw "initdb 失败：$($init.Text)" }
        $created = $true
    }

    $pgCtl = Join-Path $Runtime.PgBin 'pg_ctl.exe'
    $serviceOptions = "-p $Port -h 127.0.0.1"
    $existing = Get-Service -Name $Runtime.PostgresService -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        $imagePath = [string](Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($Runtime.PostgresService)" -ErrorAction SilentlyContinue).ImagePath
        $current = $imagePath.IndexOf($pgCtl, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 -and $imagePath.Contains("-p $Port ") -and $imagePath.IndexOf($Runtime.PgData, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
        if (-not $current) {
            Write-Step "重新注册服务 $($Runtime.PostgresService)（程序路径或端口已变化）。"
            Stop-NativeServiceIfPresent -Name $Runtime.PostgresService
            $unregister = Invoke-NativeTool -FilePath $pgCtl -Arguments @('unregister', '-N', $Runtime.PostgresService)
            if ($unregister.ExitCode -ne 0) { throw "pg_ctl unregister 失败：$($unregister.Text)" }
            $existing = $null
        }
    }
    if ($null -eq $existing) {
        Write-Step "注册服务 $($Runtime.PostgresService)（127.0.0.1:$Port）。"
        $register = Invoke-NativeTool -FilePath $pgCtl -Arguments @('register', '-N', $Runtime.PostgresService, '-D', $Runtime.PgData, '-o', $serviceOptions, '-S', 'auto', '-w', '-t', '120')
        if ($register.ExitCode -ne 0) { throw "pg_ctl register 失败：$($register.Text)" }
    }
    if ((Get-Service -Name $Runtime.PostgresService).Status -ne 'Running') {
        Write-Step "启动服务 $($Runtime.PostgresService)。"
        Start-Service -Name $Runtime.PostgresService
    }
    Wait-NativePostgresReady -Runtime $Runtime -Port $Port

    $dbExists = Invoke-NativePsql -Runtime $Runtime -Port $Port -Database 'postgres' -Sql "SELECT 1 FROM pg_database WHERE datname = '$($Runtime.Database)';"
    if ($dbExists -ne '1') {
        Write-Step "创建数据库 $($Runtime.Database)。"
        Invoke-NativePsql -Runtime $Runtime -Port $Port -Database 'postgres' -Sql "CREATE DATABASE $($Runtime.Database) ENCODING 'UTF8';" | Out-Null
        $created = $true
    }
    Invoke-NativePsql -Runtime $Runtime -Port $Port -Sql 'CREATE EXTENSION IF NOT EXISTS vector;' | Out-Null
    return $created
}

function Invoke-NativeMigrations {
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)][int]$Port)
    Invoke-NativePsql -Runtime $Runtime -Port $Port -Sql 'CREATE TABLE IF NOT EXISTS offline_migration_history (migration_name TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW());' | Out-Null
    foreach ($migration in @(Get-ChildItem -LiteralPath $Runtime.Migrations -Filter '*.sql' -File | Where-Object { $_.Name -notlike '._*' } | Sort-Object Name)) {
        $escaped = $migration.Name.Replace("'", "''")
        $applied = Invoke-NativePsql -Runtime $Runtime -Port $Port -Sql "SELECT 1 FROM offline_migration_history WHERE migration_name = '$escaped' LIMIT 1;"
        if ($applied -eq '1') {
            Write-Step "跳过已执行迁移：$($migration.Name)"
            continue
        }
        Write-Step "执行迁移：$($migration.Name)"
        Invoke-NativePsql -Runtime $Runtime -Port $Port -File $migration.FullName | Out-Null
        Invoke-NativePsql -Runtime $Runtime -Port $Port -Sql "INSERT INTO offline_migration_history (migration_name) VALUES ('$escaped') ON CONFLICT (migration_name) DO NOTHING;" | Out-Null
    }
}

function Export-DockerBackendData {
    # Upgrade from the Docker package: copy /data (provider key, config overrides, draft archive, ...) and the database
    # rows out of the old compose project, then remove its containers (volumes are kept) so 18001/8090 are free.
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)][string]$ExportRoot)

    $result = [ordered]@{ attempted = $false; appData = $false; databaseDump = ''; containersRemoved = 0; note = '' }
    $dockerExe = 'C:\Program Files\Docker\Docker\resources\bin\docker.exe'
    if (-not (Test-Path -LiteralPath $dockerExe)) { $result.note = 'docker cli not present'; return [pscustomobject]$result }
    $project = (Get-BundleMetadata).runtime.projectName
    if ([string]::IsNullOrWhiteSpace([string]$project)) { $project = 'xdisplayai' }
    $dockerHost = @('--host', 'npipe:////./pipe/dockerDesktopLinuxEngine')
    # No Go-template quotes on the command line: Windows PowerShell 5.1 mangles embedded double quotes for native
    # programs (r17 on .29: the --format template broke, the engine looked unreachable, 18001 stayed with Docker).
    $probe = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('ps', '-aq', '--filter', "label=com.docker.compose.project=$project"))
    if ($probe.ExitCode -ne 0) {
        $result.note = 'docker engine not reachable; old stack (if any) left as is'
        Write-Step ('未连上 Docker 引擎，跳过旧 Docker 后端数据迁移：' + $probe.Text)
        return [pscustomobject]$result
    }
    $ids = @($probe.Output | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[0-9a-f]{12,64}$' })
    if ($ids.Count -eq 0) { $result.note = 'no old compose containers'; return [pscustomobject]$result }
    $inspect = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('inspect') + $ids)
    if ($inspect.ExitCode -ne 0) { throw "docker inspect 旧容器失败：$($inspect.Text)" }
    # PS 5.1 ConvertFrom-Json emits a JSON array as ONE pipeline object; assign first, then enumerate (r18: "1 container")
    $parsed = $inspect.Text | ConvertFrom-Json
    $containers = @(foreach ($item in @($parsed)) {
        [pscustomobject]@{ Id = [string]$item.Id; Service = [string]$item.Config.Labels.'com.docker.compose.service'; State = [string]$item.State.Status }
    })
    $result.attempted = $true
    Write-Step "检测到旧 Docker 后端（$($containers.Count) 个容器），迁移数据后移除容器（数据卷保留）。"
    Ensure-Directory -Path $ExportRoot

    $app = $containers | Where-Object { $_.Service -eq 'orchestration-app' } | Select-Object -First 1
    if ($null -ne $app) {
        $copy = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('cp', "$($app.Id):/data", (Join-Path $ExportRoot 'data')))
        $result.appData = ($copy.ExitCode -eq 0)
        if (-not $result.appData) { Write-Step "复制旧 /data 失败：$($copy.Text)" }
    }
    $pg = $containers | Where-Object { $_.Service -eq 'postgres' } | Select-Object -First 1
    if ($null -ne $pg) {
        if ($pg.State -ne 'running') { Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('start', $pg.Id)) | Out-Null; Start-Sleep -Seconds 5 }
        $dump = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('exec', $pg.Id, 'pg_dump', '-U', 'postgres', '-d', 'ai_orchestration', '--data-only', '--disable-triggers', '--exclude-table=offline_migration_history', '-f', '/tmp/xdai-native-upgrade.sql'))
        if ($dump.ExitCode -eq 0) {
            $dumpPath = Join-Path $ExportRoot 'ai_orchestration-data.sql'
            $copyDump = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('cp', "$($pg.Id):/tmp/xdai-native-upgrade.sql", $dumpPath))
            if ($copyDump.ExitCode -eq 0) { $result.databaseDump = $dumpPath }
        }
        else { Write-Step "导出旧数据库失败：$($dump.Text)" }
    }
    foreach ($container in $containers) {
        $remove = Invoke-NativeTool -FilePath $dockerExe -Arguments ($dockerHost + @('rm', '-f', $container.Id))
        if ($remove.ExitCode -eq 0) { $result.containersRemoved++ }
    }
    return [pscustomobject]$result
}

function Import-DockerBackendData {
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)]$Export, [Parameter(Mandatory = $true)][int]$Port, [bool]$DatabaseIsNew)
    $result = [ordered]@{ appDataCopied = $false; databaseRestored = $false; providerKey = $false }
    $root = Join-Path (Get-InstallStateLayout).DataRoot 'upgrade-from-docker'
    $exportData = Join-Path $root 'data'
    if ($Export.appData -and (Test-Path -LiteralPath $exportData)) {
        # existing native files win (/XC /XN /XO: only add files the native data dir does not have yet)
        & robocopy.exe $exportData $Runtime.AppDataRoot /E /XC /XN /XO /NFL /NDL /NJH /NJS /NP /R:1 /W:1 | Out-Null
        $result.appDataCopied = ($LASTEXITCODE -lt 8)
        $result.providerKey = Test-Path -LiteralPath (Join-Path $Runtime.AppDataRoot 'provider_key.json')
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$Export.databaseDump) -and (Test-Path -LiteralPath $Export.databaseDump)) {
        if ($DatabaseIsNew) {
            try {
                # pg_dump >= 15.14 (the Docker image) emits \restrict / \unrestrict meta-commands that psql 15.13 rejects
                $importPath = [System.IO.Path]::ChangeExtension([string]$Export.databaseDump, '.import.sql')
                $lines = [System.IO.File]::ReadAllLines([string]$Export.databaseDump, (New-Object System.Text.UTF8Encoding($false)))
                [System.IO.File]::WriteAllLines($importPath, @($lines | Where-Object { $_ -notmatch '^\\(un)?restrict(\s|$)' }), (New-Object System.Text.UTF8Encoding($false)))
                Invoke-NativePsql -Runtime $Runtime -Port $Port -File $importPath | Out-Null
                $result.databaseRestored = $true
            }
            catch { Write-Step "旧数据库数据导入失败，已保留导出文件 $($Export.databaseDump)：$($_.Exception.Message)" }
        }
        else { Write-Step '本机原生数据库已有数据，不覆盖；旧 Docker 数据库导出文件保留备查。' }
    }
    return [pscustomobject]$result
}

function Install-NativeFonts {
    param([Parameter(Mandatory = $true)][string]$FontSourceDir)
    # The browser solver draws pages with local("OPPOSans40") / local("OPPOSans-Bold") / local("SourceHanSansCN-Regular"): they must be system fonts.
    $fonts = @(
        @{ File = 'OPPO Sans 4.0.ttf'; Registry = 'OPPO Sans 4.0 (TrueType)' },
        @{ File = 'SourceHansCN.otf'; Registry = 'Source Han Sans CN Regular (OpenType)' },
        @{ File = 'OPPOSans-Bold.ttf'; Registry = 'OPPO Sans Bold (TrueType)' }
    )
    $fontsDir = Join-Path $env:WINDIR 'Fonts'
    foreach ($font in $fonts) {
        $source = Join-Path $FontSourceDir $font.File
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "缺少字体文件：$source" }
        $target = Join-Path $fontsDir $font.File
        if (-not (Test-Path -LiteralPath $target -PathType Leaf) -or (Get-Item -LiteralPath $target).Length -ne (Get-Item -LiteralPath $source).Length) {
            Copy-Item -LiteralPath $source -Destination $target -Force
        }
        New-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts' -Name $font.Registry -Value $font.File -PropertyType String -Force | Out-Null
    }
}

function Install-NativeOcrModels {
    param([Parameter(Mandatory = $true)]$Runtime, [Parameter(Mandatory = $true)][string]$WorkspaceDrive)
    # app/agents/strict_local_text_geometry.py hard-codes /opt/strict-ocr/models; on Windows that resolves against the
    # drive of the service's working directory (backend-line ticket: make it configurable).
    $target = Join-Path ($WorkspaceDrive.TrimEnd('\') + '\') 'opt\strict-ocr\models'
    Ensure-Directory -Path $target
    & robocopy.exe $Runtime.OcrModels $target /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "复制 OCR 模型失败：$target" }
    return $target
}

function Install-NativeWinSWService {
    param(
        [Parameter(Mandatory = $true)]$Runtime,
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Xml
    )
    Ensure-Directory -Path $Runtime.ServicesRoot
    $exe = Join-Path $Runtime.ServicesRoot "$Id.exe"
    $xmlPath = Join-Path $Runtime.ServicesRoot "$Id.xml"
    $existing = Get-Service -Name $Id -ErrorAction SilentlyContinue
    if ($null -ne $existing) {
        Stop-NativeServiceIfPresent -Name $Id
        $uninstall = Invoke-NativeTool -FilePath $exe -Arguments @('uninstall')
        if ($uninstall.ExitCode -ne 0 -and $null -ne (Get-Service -Name $Id -ErrorAction SilentlyContinue)) { & sc.exe delete $Id | Out-Null }
        for ($i = 0; $i -lt 30 -and $null -ne (Get-Service -Name $Id -ErrorAction SilentlyContinue); $i++) { Start-Sleep -Seconds 1 }
    }
    Copy-Item -LiteralPath $Runtime.WinSW -Destination $exe -Force
    Write-TextFileUtf8NoBom -Path $xmlPath -Content $Xml
    $install = Invoke-NativeTool -FilePath $exe -Arguments @('install')
    if ($install.ExitCode -ne 0) { throw "安装服务 $Id 失败：$($install.Text)" }
}

function Assert-NativePortFree {
    param([Parameter(Mandatory = $true)][int]$Port, [Parameter(Mandatory = $true)][string]$Purpose)
    # Our services are already stopped here, so a listener whose executable lives under an XDisplayAI folder is a leftover
    # of ours (orphaned python/postgres after a crash or a half-finished upgrade): stop it. Anything else is the user's
    # program: name it with its PID and stop; the installer never kills it.
    for ($attempt = 0; -not (Test-LoopbackTcpPortFree -Port $Port); $attempt++) {
        $owners = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique | ForEach-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue } | Where-Object { $null -ne $_ })
        $ours = @($owners | Where-Object { $_.Path -and $_.Path -like '*\XDisplayAI\*' })
        if ($attempt -ge 3 -or $owners.Count -eq 0 -or $ours.Count -ne $owners.Count) {
            $text = if ($owners.Count -eq 0) { '系统保留或转发（netsh interface portproxy / 端口排除范围），看不到进程' } else { ($owners | ForEach-Object { '{0}（PID {1}，{2}）' -f $_.ProcessName, $_.Id, $_.Path }) -join '；' }
            throw "本机端口 $Port（$Purpose）已被占用：$text。安装器不会结束其他程序；请关闭它（或管理员运行 taskkill /PID <PID> /F）后重新打开 XDisplay。"
        }
        Write-Step ("端口 $Port 被本软件的残留进程占用，结束：" + (($ours | ForEach-Object { '{0}（PID {1}）' -f $_.ProcessName, $_.Id }) -join '；'))
        $ours | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
    }
}

# ---- main ------------------------------------------------------------------------------------------------------
Assert-Admin
Initialize-InstallStateDirectories
$stateLayout = Get-InstallStateLayout
$runtime = Get-NativeRuntimeLayout
Initialize-NativePostgresLinks -Runtime $runtime
foreach ($required in @($runtime.Python, (Join-Path $runtime.PgBin 'pg_ctl.exe'), $runtime.WinSW, $runtime.RuntimeManifest, $runtime.PackageIdentity)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) { throw "安装目录缺少原生运行时文件：$required。请从完整离线目录重新运行安装。" }
}
$packageIdentity = Read-OptionalJsonFile -Path $runtime.PackageIdentity
$runtimeManifest = Read-OptionalJsonFile -Path $runtime.RuntimeManifest
$appPort = Get-RequiredAppHostPort

Write-Step '安装本机原生后端（无 Docker / WSL）。'
Stop-NativeServiceIfPresent -Name $runtime.BackendService
Stop-NativeServiceIfPresent -Name $runtime.EmbeddingService

$export = $null
if (-not (Test-Path -LiteralPath $runtime.DockerMigrationRecord)) {
    $export = Export-DockerBackendData -Runtime $runtime -ExportRoot (Join-Path $stateLayout.DataRoot 'upgrade-from-docker')
}

Initialize-RuntimeEnvironment | Out-Null   # workspace sync (seed -> workspace, .env preserved) + runtime.env

if ($null -ne $export -and $export.containersRemoved -gt 0) {
    # Docker Desktop releases the published ports a few seconds after the containers are gone
    for ($i = 0; $i -lt 30 -and -not ((Test-LoopbackTcpPortFree -Port $appPort) -and (Test-LoopbackTcpPortFree -Port (Get-NativeEmbeddingPort))); $i++) { Start-Sleep -Seconds 2 }
}
Assert-NativePortFree -Port $appPort -Purpose '应用 API'
Assert-NativePortFree -Port (Get-NativeEmbeddingPort) -Purpose 'embedding worker'
$postgresPort = Select-NativePostgresPort -Runtime $runtime
$runtimeEntries = Read-EnvFile -Path $stateLayout.RuntimeEnvFile
$runtimeEntries['NATIVE_POSTGRES_PORT'] = [string]$postgresPort
Write-EnvFile -Path $stateLayout.RuntimeEnvFile -Entries $runtimeEntries

foreach ($dir in @($runtime.AppDataRoot, (Join-Path $runtime.AppDataRoot 'logs'), (Join-Path $runtime.AppDataRoot 'xdisplay_images'), (Join-Path $runtime.AppDataRoot 'strict_probe\evidence'), $runtime.ServiceLogs)) { Ensure-Directory -Path $dir }
$backendEntries = Read-EnvFile -Path $stateLayout.BackendEnvFile
$backendEntries = Merge-EnvEntries -Defaults $backendEntries -Existing @{} -ForceEntries (Get-NativeBackendEnvForceEntries -AppDataRoot $runtime.AppDataRoot -PostgresPort $postgresPort -AppPort $appPort) -DropKeys @(@(Get-RetiredBackendEnvKeys) + @(Get-NativeBackendEnvDropKeys))
# The strict ground model (LaMa, s126 30-742) ships in the runtime; the backend reads data/models/ relative to its working
# directory unless told where it is. Without the file the backend keeps its previous fill.
if (Test-Path -LiteralPath $runtime.GroundModel) { $backendEntries['XDISPLAY_AI_STRICT_GROUND_MODEL_PATH'] = ConvertTo-NativeEnvPath -Path $runtime.GroundModel }
Write-EnvFile -Path $stateLayout.BackendEnvFile -Entries $backendEntries
Write-Step '已写入原生运行时基础设施配置（数据库、数据目录、无 Redis）；LLM/业务配置保持不变。'

Install-NativeFonts -FontSourceDir (Join-Path $stateLayout.BackendWorkspace 'data\fonts')
$ocrTarget = Install-NativeOcrModels -Runtime $runtime -WorkspaceDrive ([System.IO.Path]::GetPathRoot($stateLayout.BackendWorkspace))
Write-Step "OCR 模型已就位：$ocrTarget"

$databaseIsNew = Initialize-NativePostgres -Runtime $runtime -Port $postgresPort
Invoke-NativeMigrations -Runtime $runtime -Port $postgresPort

if ($null -ne $export -and $export.attempted) {
    $imported = Import-DockerBackendData -Runtime $runtime -Export $export -Port $postgresPort -DatabaseIsNew $databaseIsNew
    $migrationRecord = [ordered]@{ migratedAtUtc = [DateTime]::UtcNow.ToString('o'); export = $export; import = $imported }
    Write-TextFileUtf8NoBom -Path $runtime.DockerMigrationRecord -Content ($migrationRecord | ConvertTo-Json -Depth 5)
    Write-Step ("旧 Docker 后端数据迁移：/data=" + $imported.appDataCopied + " provider key=" + $imported.providerKey + " 数据库=" + $imported.databaseRestored + "；已移除旧容器 " + $export.containersRemoved + " 个（数据卷保留）。")
}

$serviceEnvironment = [ordered]@{
    PLAYWRIGHT_BROWSERS_PATH = $runtime.Browsers
    PYTHONUTF8 = '1'
    PYTHONIOENCODING = 'utf-8'
    PYTHONDONTWRITEBYTECODE = '1'
}
Install-NativeWinSWService -Runtime $runtime -Id $runtime.EmbeddingService -Xml (New-WinSWServiceXml `
    -Id $runtime.EmbeddingService -DisplayName 'XDisplay AI Embedding Worker' -Description 'XDisplay AI offline backend: embedding worker (127.0.0.1:8090).' `
    -Executable $runtime.Python -Arguments 'scripts\embedding_http_service.py' -WorkingDirectory $stateLayout.BackendWorkspace `
    -LogPath $runtime.ServiceLogs -Environment $serviceEnvironment)
Install-NativeWinSWService -Runtime $runtime -Id $runtime.BackendService -Xml (New-WinSWServiceXml `
    -Id $runtime.BackendService -DisplayName 'XDisplay AI Backend' -Description "XDisplay AI offline backend: orchestration API (127.0.0.1:$appPort)." `
    -Executable $runtime.Python -Arguments "-m uvicorn app.main:app --host 127.0.0.1 --port $appPort" -WorkingDirectory $stateLayout.BackendWorkspace `
    -LogPath $runtime.ServiceLogs -Environment $serviceEnvironment -DependsOn @($runtime.PostgresService, $runtime.EmbeddingService))
Write-Step '启动原生后端服务。'
Start-Service -Name $runtime.EmbeddingService
Start-Service -Name $runtime.BackendService

& (Join-Path $PSScriptRoot '..\health\Test-Health.ps1') -TimeoutSeconds 420 | Out-Null

$record = [ordered]@{
    packageId = [string]$packageIdentity.packageId
    packageVersion = [string]$packageIdentity.packageVersion
    runtimeTreeSha256 = [string]$runtimeManifest.treeSha256
    postgresPort = $postgresPort
    installRoot = (Get-InstallRoot)
    installedAtUtc = [DateTime]::UtcNow.ToString('o')
}
Write-TextFileUtf8NoBom -Path $runtime.InstallRecord -Content ($record | ConvertTo-Json -Depth 3)
Write-Step "本机原生后端已就绪：127.0.0.1:$appPort（PostgreSQL 127.0.0.1:$postgresPort）。"
