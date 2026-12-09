# 2026-12-09 r23：后端 prod/s115 + 客户端 s115 配套（pkg/int-6001-s115-win 9ea5c35d）

**放行版本：r23**，安装包 `XDisplayAI-0.1.4-dev.exe` SHA256 `7d676e84823a40bae350a2e8df41d380e4c3dc323d7308d0eaa07140b07b26c6`，
交付目录 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r23/`（18 个文件，`release-status.json` = `pass`，逐文件核对一致，密钥扫描通过）。
Word 走查截图：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r23-word/`（副本 `evidence/word/`）。

## 1. 与 r22 的区别

| 项 | r22 | r23 |
|---|---|---|
| 后端 | prod/s111 `da2b33cb1` | **prod/s115** `1d64d603a` |
| 客户端 | int-6001 `86f0afc2` | **`pkg/int-6001-s115-win` `9ea5c35d`** = `orch/int-6001-s115` `218c6190`（c-509b/c 改多页计划卡、c-511/512）+ cherry-pick Windows `getloadavg` 修复 `86f0afc2` |
| `Xdisplay.exe` | `A870816A…`，814,721,503 字节 | `C9E13248…`，825,478,174 字节；c126 Windows 门 8 passed |
| 提示词表 | — | `turn_reader` v1.0→v1.3、`attachment_reader` v1.1、新增 `page_edit_reader:v1.1`、`edit_part_reader:v1.0`；PAGE_HTML v24、STYLESHEET v7 不变 |
| 依赖 / 迁移 / 字体 | — | s111→s115 都没变，原生运行时套件原样复用 |

s115 上线脚本要求 `.env` 里没有 `PROMPT_VERSIONS` / `PAGE_HTML_PROMPT_VERSION` / `STYLESHEET_CONTRACT_VERSION` / `SKETCH_VISION_TIMEOUT_SECONDS`：本地版 `.env` 模板本来就不写这几个键。

`orch/int-6001-s115` 是在 `getloadavg` 修复推上 int-6001 之前切出来的，原样在 Windows 上编不过；集成线合并 int-6001 后就自带，`pkg/int-6001-s115-win` 只为本包存在。

## 2. 先给包、后验收（本轮新流程）

编译 + 回传校验通过后（00:49），先把包放到 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r23-unverified/`（带 `NOT_READY.txt`），验收照常进行；交付后逐文件比对（`evidence/early-unverified.sha256` vs `evidence/delivered.sha256`）：

- 安装程序 `XDisplayAI-0.1.4-dev.exe`、MSI、10 个 cab、`VC_redist.x64.exe`、`.wixpdb`：**逐字节一致**。
- 只差放行标记：`NOT_READY.txt`（先给的有）、`release-status.json`；以及 `input-pins.json` / `cached-release-pins.json` 里的 `generatedAtUtc` 时间戳（放行时重新生成，内容不变）和 `artifacts-dev.json` 里这几个文件的校验和。

## 3. .29 结果

| 场景 | 结果 |
|---|---|
| 场景二：已装 **r22（上一次交付）** → 升级 r23 | `SCENARIO2_UPGRADE_PASS` **20/20 门**；升级 148.8 s，不重启 |
| 二次启动（升级后） | 2.1 s，健康即跳过 |
| 全清 | `WIPE_CLEAN` |
| 场景一：全新安装 | `SCENARIO1_FRESH_PASS` **18/18 门** |
| 二次启动（全新后） | 2.1 s |
| Word 16 项 + 保存门 | 走查截图齐全；保存门 `SAVED bytes=145544` |
| **真实 AI 生成（s115）** | 测试 key 经剪贴板注入（不落文件），`strictVision available=true upstream=bailian`；新建工程 2301（800×480），发送"做一个设备监控首页，深色工业风"，`preview_ready`，应用到页面（6 个控件、2 个变量），保存，关闭重开后工程完好。`evidence/ai-check-r23-s115.txt`：运行版本 `1d64d603a`、字体备选在、两个 OPPO 字体已注册、无 TCP_MAXSEG、字体不可用 0 次、WinError 10042 0 次、`llmSucceeded=1` |

AI 面板上一度显示"服务端版本旧，不能自动识别附件"和"设计图/整工程通道当前不可用：strict_vision_model_pin_mismatch"：
这个客户端进程是 09:06 Word 走查时启动的（那时还没配 key），健康状态只在启动时取一次。后端此时的健康回包（`evidence/health-r23-s115.txt`）是 `available=true`、32 个能力位含 `attachmentReadingV1`；
关闭客户端重开后两条提示都消失、附件"添加"可用（`evidence/ai-s115-after-restart.png`）。不是包的问题；客户端在 key 配好后不刷新健康状态，真实用户在客户端里配 key 的路径是否会刷新，留给客户端线确认。

## 4. 其它

- one-click `client` 等待编译时把并发 qga 调用混进来的旧状态行（2026-11-24 的 `FAIL`）当成失败而中断；现在只看时间戳最新的一行（`843845f`）。
- 用安装路径的样例 MSI 在 builder 上试装时，因为 builder 上残留一个 2026-08 的 0.1.0 测试安装（注册表 `InstallRoot` 还在），样例被"升级沿用旧目录"的规则装进了 `C:\Program Files\XDisplayAI`，卸载时删掉了这个旧安装的两个脚本，并把目录权限改成了新规则。builder 出包不用这个安装（源码树在 `T:\source-e2e27dd8`），未清理，等用户决定。

## 5. 未覆盖

- 后端热更新的三种拒绝情形仍只在单元测试里验证。
- 客户端快速更新通道仍待做。
