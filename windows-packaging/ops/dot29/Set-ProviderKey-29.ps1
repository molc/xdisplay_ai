# Reads the key from the clipboard (never from a file), POSTs it to the local backend, clears the clipboard.
$out = '\\tsclient\results\xdai\provider-key.txt'; Set-Content $out 'WAITING' -Encoding UTF8
Add-Type -AssemblyName System.Windows.Forms
$key = ''
for ($i = 0; $i -lt 90; $i++) { $c = [System.Windows.Forms.Clipboard]::GetText().Trim(); if ($c -match '^sk-[0-9A-Za-z._-]{20,}$') { $key = $c; break }; Start-Sleep 1 }
if (-not $key) { Set-Content $out 'NO_KEY_ON_CLIPBOARD' -Encoding UTF8; exit 1 }
[System.Windows.Forms.Clipboard]::Clear()
$body = @{ apiKey = $key; provider = 'bailian'; baseUrl = 'https://dashscope.aliyuncs.com/compatible-mode/v1' } | ConvertTo-Json -Compress
$key = $null
try {
    $r = Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:18001/api/v1/assistant/provider-key' -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
    $body = $null
    $h = Invoke-RestMethod -Uri 'http://127.0.0.1:18001/api/v1/assistant/health'
    Set-Content $out ("SAVED configured=$($r.configured) masked=$($r.apiKey) provider=$($r.provider) baseUrl=$($r.baseUrl) strictVision=" + ($h.strictVisionRuntime | ConvertTo-Json -Compress)) -Encoding UTF8
} catch { $body = $null; Set-Content $out ('FAIL ' + $_.Exception.Message) -Encoding UTF8 }
