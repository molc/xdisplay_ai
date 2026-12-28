param(
    [Parameter(Mandatory = $true)]
    [string]$SourcePath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\common\Common.ps1')
. (Join-Path $PSScriptRoot 'PromptPinMigration.ps1')

function Invoke-ElevatedSelf {
    $arguments = @(
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        "`"$PSCommandPath`"",
        '-SourcePath',
        "`"$SourcePath`""
    )
    $process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $arguments -Wait -PassThru
    exit $process.ExitCode
}

function Get-NormalizedPathValue {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [System.IO.Path]::GetFullPath((Resolve-Path $Path).Path).TrimEnd('\', '/')
}

if (-not (Test-IsAdministrator)) {
    Invoke-ElevatedSelf
}

if ((Test-Path $SourcePath -PathType Leaf) -and $SourcePath.EndsWith('.zip', [System.StringComparison]::OrdinalIgnoreCase)) {
    # A backend update package from ops/host/make-backend-update.py: the snapshot files at the zip root.
    $extracted = Join-Path $env:TEMP ('xdai-backend-update-' + [guid]::NewGuid().ToString('N'))
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path $SourcePath).Path, $extracted)
    $SourcePath = $extracted
}

if (-not (Test-Path $SourcePath -PathType Container)) {
    throw "后端源码目录不存在：$SourcePath"
}

$resolvedSource = (Resolve-Path $SourcePath).Path
if (-not (Test-Path (Join-Path $resolvedSource 'app\main.py') -PathType Leaf)) {
    throw "后端源码目录缺少 app\main.py：$resolvedSource"
}

$layout = Initialize-DevelopmentWorkspace
if ([string]::Equals(
        (Get-NormalizedPathValue -Path $resolvedSource),
        (Get-NormalizedPathValue -Path $layout.BackendWorkspace),
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
    throw '后端更新源目录不能是当前 workspace 本身。'
}

$logPath = Join-Path $layout.LogsRoot 'backend-update.log'
Start-Transcript -Path $logPath -Append | Out-Null
try {
    $native = Test-NativeRuntimeMode
    if ($native) {
        $nativeRuntime = Get-NativeRuntimeLayout
        $blockers = @(Get-BackendHotUpdateBlockers -NewSource $resolvedSource -CurrentSource $layout.BackendWorkspace -InstalledMigrationsDir $nativeRuntime.Migrations -SystemFontsDir (Join-Path $env:WINDIR 'Fonts'))
        if ($blockers.Count -gt 0) {
            throw ('这次后端变化不能只换源码，需要出完整安装包：' + ($blockers -join '；'))
        }
        $previousRevision = ''
        $previousRevisionFile = Join-Path $layout.BackendWorkspace 'SOURCE_REVISION.txt'
        if (Test-Path -LiteralPath $previousRevisionFile -PathType Leaf) { $previousRevision = ([System.IO.File]::ReadAllText($previousRevisionFile)).Trim() }
        Write-Step '停止后端与 embedding 服务（数据库保持运行）。'
        foreach ($name in @($nativeRuntime.BackendService, $nativeRuntime.EmbeddingService)) { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue }
    }
    Write-Step "同步后端源码：$resolvedSource -> $($layout.BackendWorkspace)"
    $robocopyArguments = @(
        $resolvedSource,
        $layout.BackendWorkspace,
        '/MIR',
        '/R:2',
        '/W:1',
        '/NFL',
        '/NDL',
        '/NJH',
        '/NJS',
        '/NP',
        '/XF',
        '.env',
        '.DS_Store',
        '/XD',
        '.git',
        '.venv',
        '.mypy_cache',
        '.pytest_cache',
        '.ruff_cache',
        '__pycache__',
        'node_modules',
        'scratchpad-logs',
        'render_debug'
    )
    & robocopy.exe @robocopyArguments | Out-Host
    $robocopyExitCode = $LASTEXITCODE
    if ($robocopyExitCode -ge 8) {
        throw "后端源码同步失败，robocopy exit code: $robocopyExitCode"
    }

    if (-not (Test-Path $layout.BackendEnvFile -PathType Leaf)) {
        throw "后端 workspace 缺少本机配置文件：$($layout.BackendEnvFile)"
    }

    if ($native) {
        $retired = Remove-RetiredBackendEnvKeys -EnvPath $layout.BackendEnvFile
        if ($retired.Changed) { Write-Step ('已删除退役 .env 键：' + ($retired.Removed -join ', ')) }
        Sync-ProjectAssemblySetting -Layout $layout
        Write-Step '启动 embedding 与后端服务。'
        foreach ($name in @($nativeRuntime.EmbeddingService, $nativeRuntime.BackendService)) { Start-Service -Name $name }
        & (Join-Path $PSScriptRoot '..\health\Test-Health.ps1') -TimeoutSeconds 300
        $newRevision = ''
        $newRevisionFile = Join-Path $layout.BackendWorkspace 'SOURCE_REVISION.txt'
        if (Test-Path -LiteralPath $newRevisionFile -PathType Leaf) { $newRevision = ([System.IO.File]::ReadAllText($newRevisionFile)).Trim() }
        $record = [ordered]@{ from = $previousRevision; to = $newRevision; source = $resolvedSource; updatedAtUtc = [DateTime]::UtcNow.ToString('o') }
        $record | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $layout.ConfigRoot 'backend-hotfix.json') -Encoding UTF8
        Write-Step "后端源码已热更新：$previousRevision -> $newRevision（下次安装新包时以包内源码为准）。"
        return
    }

    Initialize-RuntimeEnvironment | Out-Null
    Assert-Command -Name 'docker'
    # s70: behaviour pins come from the backend code defaults; only retired override keys are removed.
    $retired = Remove-RetiredBackendEnvKeys -EnvPath $layout.BackendEnvFile
    if ($retired.Changed) {
        Write-Step ("已删除退役 .env 键：" + ($retired.Removed -join ', '))
    }
    Write-Step '重启 embedding-worker 和 orchestration-app。'
    Invoke-Compose -Arguments @('restart', 'embedding-worker', 'orchestration-app')
    & (Join-Path $PSScriptRoot '..\health\Test-Health.ps1') -TimeoutSeconds 300
    Write-Step '后端源码更新完成。'
}
finally {
    try {
        Stop-Transcript | Out-Null
    }
    catch {
    }
}
