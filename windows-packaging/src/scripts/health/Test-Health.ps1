param(
    [int]$TimeoutSeconds = 300
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\common\Common.ps1')

Initialize-InstallStateDirectories
$stateLayout = Get-InstallStateLayout
if (-not (Test-Path -LiteralPath $stateLayout.RuntimeEnvFile)) {
    Initialize-RuntimeEnvironment | Out-Null
}

$backendEnv = Read-EnvFile -Path $stateLayout.BackendEnvFile
if ($backendEnv[(Get-ProjectAssemblyKey)] -ne 'true') {
    throw '本机配置缺少整工程组装开关，需要重新初始化。'
}
$deadline = (Get-Date).AddSeconds($TimeoutSeconds)
$runtimeSettings = Get-RuntimeSettings
$requiredPort = Get-RequiredAppHostPort
$appPort = if ($runtimeSettings.Contains('APP_HOST_PORT') -and -not [string]::IsNullOrWhiteSpace([string]$runtimeSettings['APP_HOST_PORT'])) {
    [int]$runtimeSettings['APP_HOST_PORT']
}
else {
    $requiredPort
}
if ($appPort -ne $requiredPort) {
    throw "runtime.env 的 APP_HOST_PORT=$appPort，合同要求必须是 $requiredPort。安装器不会改用其他端口。"
}

$baseUrl = "http://127.0.0.1:$requiredPort"
$lastError = ''
$attempt = 0
$probeTimeoutSec = 15
if ($probeTimeoutSec -gt $TimeoutSeconds) {
    $probeTimeoutSec = [Math]::Max(1, $TimeoutSeconds)
}

$healthzStatus = 0
$assistantStatus = 0

while ((Get-Date) -lt $deadline) {
    $attempt++
    $remaining = [int][Math]::Max(0, ($deadline - (Get-Date)).TotalSeconds)
    $requestTimeout = [Math]::Min($probeTimeoutSec, [Math]::Max(1, $remaining))
    try {
        $healthz = Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/healthz" -TimeoutSec $requestTimeout
        $assistant = Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/api/v1/assistant/health" -TimeoutSec $requestTimeout
        $healthzStatus = [int]$healthz.StatusCode
        $assistantStatus = [int]$assistant.StatusCode
        if ($healthzStatus -eq 200 -and $assistantStatus -eq 200) {
            $projectState = Get-ProjectGenerationReadiness -Health ($assistant.Content | ConvertFrom-Json) -ReadProviderStatus {
                Invoke-RestMethod -Uri "$baseUrl/api/v1/assistant/provider-key" -TimeoutSec $requestTimeout
            }
        }
        if ($healthzStatus -eq 200 -and $assistantStatus -eq 200 -and (Test-NativeRuntimeMode)) {
            $nativeFacts = Get-NativeBackendOriginFacts -RequiredPort $requiredPort
            $nativeOrigin = Test-NativeBackendOrigin `
                -ListenerProcessPath $nativeFacts.ListenerProcessPath `
                -ExpectedPythonPath (Get-NativeRuntimeLayout).Python `
                -BackendServiceStatus $nativeFacts.BackendServiceStatus `
                -PortProxyEntries $nativeFacts.PortProxyEntries `
                -RequiredPort $requiredPort
            if (-not $nativeOrigin.Ok) {
                throw ("本机后端归属检查失败：" + ($nativeOrigin.Reasons -join '；'))
            }
            [pscustomobject]@{
                baseUrl = $baseUrl
                healthz = $healthzStatus
                assistantApi = $assistantStatus
                projectGeneration = $projectState
                origin = 'local'
                runtime = 'native'
                status = 'ok'
            } | ConvertTo-Json
            return
        }
        if ($healthzStatus -eq 200 -and $assistantStatus -eq 200) {
            $facts = Get-LocalBackendOriginFacts -HealthzStatus $healthzStatus -AssistantStatus $assistantStatus -RequiredPort $requiredPort
            $origin = Test-LocalBackendOrigin `
                -HealthzStatus $facts.HealthzStatus `
                -AssistantStatus $facts.AssistantStatus `
                -PublishedBinding $facts.PublishedBinding `
                -ListenerProcess $facts.ListenerProcess `
                -PortProxyEntries $facts.PortProxyEntries `
                -RunningServices $facts.RunningServices `
                -DockerHost $facts.DockerHost `
                -ServerOs $facts.ServerOs `
                -OperatingSystem $facts.OperatingSystem `
                -RequiredPort $requiredPort
            if (-not $origin.Ok) {
                throw ("本机后端归属检查失败：" + ($origin.Reasons -join '；'))
            }

            [pscustomobject]@{
                baseUrl = $baseUrl
                healthz = $healthzStatus
                assistantApi = $assistantStatus
                projectGeneration = $projectState
                origin = 'local'
                status = 'ok'
            } | ConvertTo-Json
            return
        }
        $lastError = "healthz=$healthzStatus assistant=$assistantStatus"
    }
    catch [System.IO.InvalidDataException] { throw }
    catch {
        $lastError = $_.Exception.Message
        $healthzStatus = 0
        $assistantStatus = 0
    }

    Write-Step (New-BoundedWaitStatus -Stage '等待本机 127.0.0.1:18001 健康检查' -Attempt $attempt -MaxAttempts ([Math]::Max($attempt, [int][Math]::Ceiling($TimeoutSeconds / 5))) -LastError $lastError -TimeoutSeconds $remaining)
    Start-Sleep -Seconds 5
}

$ownerText = if (Test-NativeRuntimeMode) { '本包原生运行时归属' } else { '本地 Docker 归属' }
throw "应用健康检查失败（本机 $baseUrl，$TimeoutSeconds 秒内未同时满足 HTTP 200 与$ownerText）：$lastError"
