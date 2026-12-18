param(
    [ValidateSet('docker', 'native')]
    [string]$RuntimeMode = 'docker'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\\common\\Common.ps1')

Assert-Admin
Initialize-InstallStateDirectories

function Test-DockerDesktopInstalled {
    if (Test-Path 'C:\\Program Files\\Docker\\Docker\\Docker Desktop.exe') {
        return $true
    }

    return Test-Path 'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Docker Desktop'
}

function Test-VCRuntimeInstalled {
    # Either registry view, or the DLLs themselves: 12-18 a PC ran the backend fine yet had no 64-bit-view key.
    foreach ($view in @([Microsoft.Win32.RegistryView]::Registry64, [Microsoft.Win32.RegistryView]::Registry32)) {
        try {
            $key = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, $view).OpenSubKey('SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64')
            if ($null -ne $key -and [int]$key.GetValue('Installed', 0) -eq 1) { return $true }
        }
        catch {
        }
    }
    $system = Join-Path $env:WINDIR $(if ([Environment]::Is64BitProcess) { 'System32' } else { 'Sysnative' })
    return (Test-Path -LiteralPath (Join-Path $system 'vcruntime140.dll')) -and (Test-Path -LiteralPath (Join-Path $system 'msvcp140.dll'))
}

if ($RuntimeMode -eq 'native') {
    Write-Step '检查本机原生运行时前置依赖（VC++ 运行库）。'
    if (-not (Test-VCRuntimeInstalled)) {
        $redist = Join-Path $PSScriptRoot '..\..\prerequisites\VC_redist.x64.exe'
        if (Test-Path -LiteralPath $redist) {
            Write-Step '未检测到 VC++ 运行库，用安装目录自带的 VC_redist.x64.exe 安装。'
            $process = Start-Process -FilePath $redist -ArgumentList '/install', '/quiet', '/norestart' -Wait -PassThru
            Write-Step "VC_redist.x64.exe 退出码：$($process.ExitCode)"
        }
    }
    if (-not (Test-VCRuntimeInstalled)) {
        throw '本机缺少 Microsoft Visual C++ 运行库，且自动安装未成功。请在安装包目录运行 XDisplayAI-0.1.4-dev.exe（不要直接运行 .msi），或先运行同目录的 VC_redist.x64.exe。'
    }
    return [pscustomobject]@{ RebootRequired = $false; RebootReasons = @() }
}

function Test-PendingReboot {
    $rebootSignalPaths = @(
        'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Component Based Servicing\\RebootPending',
        'HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\WindowsUpdate\\Auto Update\\RebootRequired'
    )

    foreach ($path in $rebootSignalPaths) {
        if (Test-Path $path) {
            return $true
        }
    }

    $sessionManager = Get-ItemProperty 'HKLM:\\SYSTEM\\CurrentControlSet\\Control\\Session Manager' -ErrorAction SilentlyContinue
    if ($null -eq $sessionManager) {
        return $false
    }

    $pendingRenameProperty = $sessionManager.PSObject.Properties['PendingFileRenameOperations']
    if ($null -eq $pendingRenameProperty -or $null -eq $pendingRenameProperty.Value) {
        return $false
    }
    $entries = @($pendingRenameProperty.Value | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if (Test-PendingFileRenameRequiresReboot -Entries $entries) {
        return $true
    }
    if ($entries.Count -gt 0) {
        Write-Step "忽略 $($entries.Count) 条与 WSL/Docker/驱动无关的 PendingFileRenameOperations（临时文件/浏览器更新等），不要求重启。"
    }
    return $false
}

$restartRequired = $false
$restartReasons = New-Object System.Collections.Generic.List[string]

Write-Step '检查并安装离线前置依赖。'

$featureNames = @(
    'Microsoft-Windows-Subsystem-Linux',
    'VirtualMachinePlatform'
)

foreach ($featureName in $featureNames) {
    $feature = Get-WindowsOptionalFeature -Online -FeatureName $featureName -ErrorAction Stop
    $stateName = Get-OptionalFeatureStateName -Feature $feature
    if ($stateName -eq 'Enabled') {
        continue
    }

    if ($stateName -eq 'EnablePending' -or $stateName -eq 'DisablePending') {
        $restartRequired = $true
        $restartReasons.Add("Windows 可选功能 $featureName 处于 $stateName，需要重启后继续")
        continue
    }

    Write-Step "启用 Windows 可选功能：$featureName（当前状态：$(if ([string]::IsNullOrWhiteSpace($stateName)) { 'unknown' } else { $stateName })）"
    try {
        Enable-WindowsOptionalFeature -Online -FeatureName $featureName -All -NoRestart -ErrorAction Stop | Out-Null
    }
    catch {
        throw "启用 Windows 可选功能 $featureName 失败：$($_.Exception.Message)。请确认离线功能源可用后重试，不要忽略该错误继续安装 Docker。"
    }
    $restartRequired = $true
    $restartReasons.Add("启用 Windows 可选功能：$featureName")
}

if ($restartRequired) {
    Write-Warning '已变更 Windows 可选功能，将在重启后继续执行离线安装流程。'
    Write-Step '前置依赖阶段完成。'
    return [pscustomobject]@{
        RebootRequired = $true
        RebootReasons = @($restartReasons)
    }
}

Write-Step '验证 bundle 已安装关键前置依赖。'

$missingInstalledComponents = @()
if (-not (Test-VCRuntimeInstalled)) {
    $missingInstalledComponents += 'VC++ Runtime'
}
if (-not (Test-DockerDesktopInstalled)) {
    $missingInstalledComponents += 'Docker Desktop'
}

if ($missingInstalledComponents.Count -gt 0) {
    throw "以下前置依赖在 MSI 安装后仍未安装：$($missingInstalledComponents -join ', ')。请从包含 bundle.exe 的完整离线目录重新运行安装，不要单独运行 MSI 或 Complete Offline Setup。"
}

if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) {
    throw '未找到 wsl.exe。请确认系统已安装 WSL 组件后重新运行 bundle.exe。'
}

Write-Step '设置 WSL 默认版本为 2。'
& wsl.exe --set-default-version 2 | Out-Null
$wslDefaultVersionExitCode = $LASTEXITCODE
if ($wslDefaultVersionExitCode -ne 0) {
    if (Test-PendingReboot) {
        throw "设置 WSL 默认版本为 2 失败，退出码：$wslDefaultVersionExitCode；系统仍存在待重启标记。已停止再次自动重启以避免循环，请先完成系统重启后重新运行安装。"
    }
    throw "设置 WSL 默认版本为 2 失败，退出码：$wslDefaultVersionExitCode"
}

$pendingReboot = Test-PendingReboot
$bootstrapState = Get-BootstrapState
$pendingRebootDisposition = Get-PendingRebootDisposition `
    -PendingReboot $pendingReboot `
    -AutomaticRebootCount ([int]$bootstrapState.AutomaticRebootCount)

if ($pendingRebootDisposition -eq 'reboot') {
    $restartReasons.Add('bundle 前置依赖安装后系统仍存在待重启标记')
    Write-Warning '检测到系统待重启，将在重启后继续执行离线安装流程。'
    Write-Step '前置依赖阶段完成。'
    return [pscustomobject]@{
        RebootRequired = $true
        RebootReasons = @($restartReasons)
    }
}

if ($pendingReboot) {
    Write-Warning '重启后仍检测到待重启标记，视为残留标记并继续执行，以避免循环重启。'
}

Write-Step '前置依赖阶段完成。'

return [pscustomobject]@{
    RebootRequired = $false
    RebootReasons = @()
}
