# Non-elevated (run29p.sh). Reads \\tsclient\results\xdai\word-walk.json {run,name}, clears the project folder the walk
# will create, starts a watcher that records when <name>.json (the saved project) appears, then launches the client.
$share='\\tsclient\results\xdai'
$cfg=Get-Content (Join-Path $share 'word-walk.json') -Raw | ConvertFrom-Json
$run=$cfg.run; $name=$cfg.name
$proj="C:\Users\admin\Downloads\$name"
foreach($p in Get-Process Xdisplay -ErrorAction SilentlyContinue){ $null=$p.CloseMainWindow() }   # the start screen closes without a prompt; never Kill (save prompt)
for($i=0;$i -lt 20 -and (Get-Process Xdisplay -ErrorAction SilentlyContinue);$i++){ Start-Sleep 1 }
if(Test-Path $proj){Remove-Item $proj -Recurse -Force}
Remove-Item (Join-Path $share "word-$run-save.txt") -Force -ErrorAction SilentlyContinue
$watch=@"
`$json='$proj\$name.json'; `$out='$share\word-$run-save.txt'
for(`$i=0;`$i -lt 1800;`$i++){ if(Test-Path `$json){ 'SAVED bytes='+(Get-Item `$json).Length+' at '+(Get-Date).ToString('o') | Set-Content -Encoding ASCII `$out; exit 0 }; Start-Sleep 1 }
'NOT_SAVED_WITHIN_1800S' | Set-Content -Encoding ASCII `$out
"@
$wf=Join-Path $env:TEMP "word-walk-watch-$run.ps1"; Set-Content -Path $wf -Value $watch -Encoding UTF8
Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$wf`"" -WindowStyle Hidden
$env:XDISPLAY_AI_BASE_URL="http://127.0.0.1:18001"; $env:XDISPLAY_AI_USE_MOCK="0"
$exe="C:\ProgramData\XDisplayAI\workspace\client\Xdisplay.exe"
Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe -Parent)
