# Backend hot update on .29: copy the update zip from the share, run the installed Update-BackendSource.ps1, record the result.
param([string]$Zip = 'XDisplayAI-backend.zip')
$out = '\\tsclient\results\xdai\hot-update.txt'; $r = @()
try {
    $ws = 'C:\ProgramData\XDisplayAI\workspace\backend'
    $r += 'before=' + ([IO.File]::ReadAllText("$ws\SOURCE_REVISION.txt")).Trim()
    $local = Join-Path $env:TEMP $Zip
    Copy-Item "\\tsclient\results\xdai\$Zip" $local -Force
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $log = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\XDisplayAI\scripts\update\Update-BackendSource.ps1' -SourcePath $local 2>&1 | Out-String
    $r += "exit=$LASTEXITCODE seconds=$([int]$sw.Elapsed.TotalSeconds)"
    $r += 'after=' + ([IO.File]::ReadAllText("$ws\SOURCE_REVISION.txt")).Trim()
    $r += 'record=' + (Get-Content 'C:\ProgramData\XDisplayAI\config\backend-hotfix.json' -Raw -ErrorAction SilentlyContinue)
    $r += 'services=' + ((Get-Service XDisplayAI-PostgreSQL, XDisplayAI-Embedding, XDisplayAI-Backend | ForEach-Object { "$($_.Name)=$($_.Status)" }) -join ',')
    $r += '--- log tail'; $r += ($log -split "`r?`n" | Where-Object { $_ -match '\[xdisplayai\]|错误|Error|失败' } | Select-Object -Last 15)
} catch { $r += 'ERROR ' + $_.Exception.Message }
$r | Set-Content $out -Encoding UTF8
