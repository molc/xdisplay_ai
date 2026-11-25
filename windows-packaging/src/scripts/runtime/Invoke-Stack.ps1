param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('start', 'stop', 'restart', 'status')]
    [string]$Action
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\common\Common.ps1')

if (Test-NativeRuntimeMode) {
    $nativeRuntime = Get-NativeRuntimeLayout
    $startOrder = @($nativeRuntime.PostgresService, $nativeRuntime.EmbeddingService, $nativeRuntime.BackendService)
    $stopOrder = @($nativeRuntime.BackendService, $nativeRuntime.EmbeddingService, $nativeRuntime.PostgresService)
    switch ($Action) {
        'start' { Write-Step '启动本机原生后端服务。'; foreach ($name in $startOrder) { Start-Service -Name $name } }
        'stop' { Write-Step '停止本机原生后端服务。'; foreach ($name in $stopOrder) { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue } }
        'restart' { Write-Step '重启本机原生后端服务。'; foreach ($name in $stopOrder) { Stop-Service -Name $name -Force -ErrorAction SilentlyContinue }; foreach ($name in $startOrder) { Start-Service -Name $name } }
        'status' { Get-Service -Name $startOrder -ErrorAction SilentlyContinue | Format-Table -AutoSize Name, Status, StartType | Out-String | Write-Output }
    }
    return
}

Initialize-RuntimeEnvironment | Out-Null


switch ($Action) {
    'start' {
        Write-Step '启动后端服务栈。'
        Invoke-Compose -Arguments @('up', '-d')
    }
    'stop' {
        Write-Step '停止后端服务栈。'
        Invoke-Compose -Arguments @('stop')
    }
    'restart' {
        Write-Step '重启后端服务栈。'
        Invoke-Compose -Arguments @('restart')
    }
    'status' {
        Write-Step '查看后端服务栈状态。'
        Invoke-Compose -Arguments @('ps')
    }
}
