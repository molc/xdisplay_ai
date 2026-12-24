$ErrorActionPreference = 'SilentlyContinue'
# ponytail: no CloseMainWindow — WM_CLOSE makes this client pop its start screen instead of the save prompt (.29, 2026-12-24); the user closes it with ×
$m = 'XDisplay 客户端还开着，安装需要替换它的文件。' + "`n`n" + '请在客户端里保存工程并关闭它（右上角 ×），然后点“重试”。' + "`n" + '点“取消”则停止安装，已装的版本保持不变。'
$sh = New-Object -ComObject WScript.Shell
while (Get-Process -Name Xdisplay) {
    if ($sh.Popup($m, 0, 'XDisplay AI 安装', 5 + 48 + 4096) -ne 4) { exit 1 }
    Start-Sleep -Seconds 3
}
exit 0
