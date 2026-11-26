# 后端工单：Windows 原生运行时上 AI 生成全部失败（客户端字体找不到）

提出方：打包线　日期：2026-11-26　涉及文件：`app/browser_solver/client_font.py`（后端 `strict/int-20261110` @ f607d0324 仍是这个写法）

## 现象

Windows 安装包（r19，后端原生运行在本机，不走 Docker）上，真实 AI 生成每次都失败，客户端显示"AI结果·请求失败"。后端日志：

```
app.browser_solver.client_font.ClientFontUnavailable: browser_solver.client_font.unavailable:
the client font 'OPPO Sans 4.0' is not installed on this host (the image installs data/fonts); nothing is measured in another font
```

字体已经装成系统字体（`C:\Windows\Fonts\OPPO Sans 4.0.ttf` 加注册表），文件与 `data/fonts` 逐字节相同。

## 原因

`font_sheet()` 只用 `local("OPPOSans40")` 取客户端字体。OPPO Sans 4.0 是可变字体（wght 100–700，默认 400）。Windows 的 DirectWrite 按命名实例给它起名，Chromium 在 Windows 上只能用实例名匹配到它，name 表里的 PostScript 名 `OPPOSans40` 匹配不到。Linux 的 fontconfig 和 macOS 的 CoreText 认这个名字，所以 .21/.20 和 Mac 上一直正常。

在 .29 上用安装包自带的 Chromium（Playwright 1.56，headless shell 1194）实测 `local()` 结果：

| 写法 | 结果 |
|---|---|
| `local("OPPOSans40")` | 加载失败 |
| `local("OPPO Sans 4.0")` | 加载失败 |
| `local("OPPO Sans 4.0 Regular")` | 加载成功 |
| `local("SourceHanSansCN-Regular")`（第二字体，静态字体） | 加载成功 |

## 建议改法

在 `local("OPPOSans40")` 后面加一个 Regular 实例名作备选。默认实例就是 Regular，字宽与现在量的完全一致。

```python
CLIENT_INSTANCE_FACE = "OPPO Sans 4.0 Regular"
"""Windows DirectWrite names a variable font by its named instances, so `local("OPPOSans40")` never matches there; the default instance is Regular."""

# font_sheet() 里：
f'@font-face{{font-family:"{CLIENT_FAMILY}";src:local("{CLIENT_FACE}"),local("{CLIENT_INSTANCE_FACE}")}}'
```

测试 `tests/unit/test_24_874_served_page_draws_the_client_font.py` 里的"字体缺失时失败关闭"用例目前只把 `CLIENT_FACE` 换成不存在的名字。加了备选后，fontconfig 也可能按实例全名找到字体，这个用例就不再失败关闭。请在该用例里同时 monkeypatch `CLIENT_INSTANCE_FACE`，并把新常量加进 `__all__`。

## 已验证

在 .29 上恢复原装可变字体（sha256 `6c7d5864…a9f4`，未做任何修改），只在已安装的后端副本里改了上面这一行，然后重启后端并从客户端发起真实百炼生成。生成、预览和应用到页面都成功了。.21/.20 和 Mac 上没有跑过，按上面的分析不受影响，请后端线在 Linux 上跑一遍上述用例。

## 附：TCP_MAXSEG（打包线已处理，无需后端改动）

`XDISPLAY_AI_TCP_MAXSEG` 在 Windows 上会让 `setsockopt` 报 WinError 10042，所有大模型连接都失败。打包线已在原生运行时的 .env 里去掉这一项（提交 0021704）。如果后端想自己兜底，可以在 `app/outbound_transport.py` 里对没有 `TCP_MAXSEG` 支持的平台跳过这个选项。
