param(
    [switch]$RemoveVolumes,
    [switch]$RemoveDataDirectory,
    # MSI uninstall custom action: native services only (they point into Program Files, which is about to go).
    # Data (pgdata, workspace, provider key) stays unless -RemoveDataDirectory. No-op for the Docker runtime.
    [switch]$UninstallServices
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\\common\\Common.ps1')

function Remove-ScheduledTaskIfPresent {
    param(
        [Parameter(Mandatory = $true)]
        [string]$TaskName
    )

    try {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
    }
    catch {
    }
}

Assert-Admin
Initialize-InstallStateDirectories
$stateLayout = Get-InstallStateLayout

function Remove-NativeServices {
    $nativeRuntime = Get-NativeRuntimeLayout
    foreach ($name in @($nativeRuntime.BackendService, $nativeRuntime.EmbeddingService)) {
        $service = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($null -eq $service) { continue }
        Write-Step "停止并删除服务 $name。"
        Stop-Service -Name $name -Force -ErrorAction SilentlyContinue
        $wrapper = Join-Path $nativeRuntime.ServicesRoot "$name.exe"
        $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        if (Test-Path -LiteralPath $wrapper) { & $wrapper uninstall 2>&1 | Out-Null }
        if ($null -ne (Get-Service -Name $name -ErrorAction SilentlyContinue)) { & sc.exe delete $name 2>&1 | Out-Null }
        $ErrorActionPreference = $previous
    }
    $pg = Get-Service -Name $nativeRuntime.PostgresService -ErrorAction SilentlyContinue
    if ($null -ne $pg) {
        Write-Step "停止并删除服务 $($nativeRuntime.PostgresService)（数据目录保留：$($nativeRuntime.PgData)）。"
        Stop-Service -Name $nativeRuntime.PostgresService -Force -ErrorAction SilentlyContinue
        $previous = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        & sc.exe delete $nativeRuntime.PostgresService 2>&1 | Out-Null
        $ErrorActionPreference = $previous
    }
    Remove-NativePostgresLinks
}

function Get-RegisteredPayloadProductCount {
    # Payload MSIs under this package's upgrade code; Windows Installer keeps the one being removed registered until it finishes.
    $upgradeCode = [string](Get-BundleMetadata).bundle.upgradeCodes.msi
    if ([string]::IsNullOrWhiteSpace($upgradeCode)) { return 1 }
    $installer = New-Object -ComObject WindowsInstaller.Installer
    $related = $installer.GetType().InvokeMember('RelatedProducts', 'GetProperty', $null, $installer, @($upgradeCode))
    return @($related | ForEach-Object { $_ }).Count
}

if ($UninstallServices) {
    if (Test-NativeRuntimeMode) {
        if ((Get-RegisteredPayloadProductCount) -gt 1) {
            # Burn removes the previous bundle after installing the new one. That MSI (REMOVE=ALL, no UPGRADINGPRODUCTCODE)
            # has just stopped the services the new package started, and runs this script from the new package's files.
            $nativeRuntime = Get-NativeRuntimeLayout
            foreach ($name in @($nativeRuntime.PostgresService, $nativeRuntime.EmbeddingService, $nativeRuntime.BackendService)) {
                Write-Step "另一份安装仍在使用服务 $name，保留并重新启动。"
                Start-Service -Name $name -ErrorAction SilentlyContinue
            }
        }
        else {
            Remove-NativeServices
        }
    }
    return
}

if (Test-NativeRuntimeMode) {
    Remove-NativeServices
    Remove-ScheduledTaskIfPresent -TaskName $stateLayout.ResumeTaskName
    Remove-ScheduledTaskIfPresent -TaskName 'XDisplayAI-BackendStartupValidation'
    Clear-BootstrapState
    if ($RemoveDataDirectory -and (Test-Path $stateLayout.DataRoot)) {
        Write-Step "删除数据目录：$($stateLayout.DataRoot)"
        Remove-Item -Path $stateLayout.DataRoot -Recurse -Force
    }
    return
}

$downArguments = @('down')
if ($RemoveVolumes) {
    $downArguments += '--volumes'
}

Write-Step '停止并移除后端服务栈。'
Invoke-Compose -Arguments $downArguments
Remove-ScheduledTaskIfPresent -TaskName $stateLayout.ResumeTaskName
Remove-ScheduledTaskIfPresent -TaskName 'XDisplayAI-BackendStartupValidation'
Clear-BootstrapState

if ($RemoveDataDirectory) {
    if (Test-Path $stateLayout.DataRoot) {
        Write-Step "删除数据目录：$($stateLayout.DataRoot)"
        Remove-Item -Path $stateLayout.DataRoot -Recurse -Force
    }
}
