# Swap the installed client exe on .29 for \\tsclient\results\xdai\newclient\Xdisplay.exe (client must be closed).
$root = ((Get-ItemProperty 'HKLM:\SOFTWARE\molc\XDisplayAI' -ErrorAction SilentlyContinue).InstallRoot)
if (-not $root) { $root = 'C:\Program Files\XDisplayAI' }; $root = $root.TrimEnd('\')
$data = if (Test-Path -LiteralPath "$root\data") { "$root\data" } else { 'C:\ProgramData\XDisplayAI' }
$c = "$data\workspace\client\Xdisplay.exe"; $o = '\\tsclient\results\xdai\swap-client.txt'
if (Get-Process Xdisplay -ErrorAction SilentlyContinue) { 'STILL_RUNNING' | Set-Content $o; exit }
Copy-Item -LiteralPath $c "$c.prev-swap" -Force; Copy-Item '\\tsclient\results\xdai\newclient\Xdisplay.exe' -Destination $c -Force
'SWAPPED ' + (Get-FileHash -LiteralPath $c).Hash.Substring(0,16) + " at $c" | Set-Content $o -Encoding UTF8
