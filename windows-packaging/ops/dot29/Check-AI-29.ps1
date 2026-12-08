# After a real AI turn on .29: installed backend revision, the Windows font fallback, no TCP_MAXSEG, and what the backend log says.
$out='\\tsclient\results\xdai\ai-check.txt'; $r=@()
$ws='C:\ProgramData\XDisplayAI\workspace\backend'
$r+='revision='+([IO.File]::ReadAllText("$ws\SOURCE_REVISION.txt")).Trim()
$r+='fontFallbackPresent='+[bool](Select-String -LiteralPath "$ws\app\browser_solver\client_font.py" -Pattern 'CLIENT_INSTANCE_FACE = "OPPO Sans 4.0 Regular"' -Quiet)
$r+='tcpMaxsegInEnv='+[bool](Select-String -LiteralPath "$ws\.env" -Pattern '^XDISPLAY_AI_TCP_MAXSEG' -Quiet)
$r+='fontRegistryValue='+(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts').'OPPO Sans 4.0 (TrueType)'
$r+='boldFontRegistryValue='+(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts').'OPPO Sans Bold (TrueType)'
$log=Get-Content 'C:\ProgramData\XDisplayAI\logs\services\XDisplayAI-Backend.err.log' -Encoding UTF8 -Tail 4000
$r+='clientFontUnavailable='+@($log | Select-String 'client_font.unavailable').Count
$r+='winerror10042='+@($log | Select-String '10042').Count
$r+='llmSucceeded='+@($log | Select-String '"status": "llm_succeeded"').Count
$r+='turnResponses='+((@($log | Select-String '"response_type": "[a-z_]+"' -AllMatches | ForEach-Object { $_.Matches } | ForEach-Object { $_.Value }) | Group-Object | ForEach-Object { "$($_.Name)x$($_.Count)" }) -join ',')
$r | Set-Content $out -Encoding UTF8
