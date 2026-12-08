# 2026-12-08 r22：后端 prod/s111 + 客户端 int-6001 86f0afc2，后端热更新首次实测

**放行版本：r22**，安装包 `XDisplayAI-0.1.4-dev.exe` SHA256 `381957dbd767fab71b2b4f18b858e93f0c343987b2049b7de819cd3872b53bc9`，
交付目录 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r22/`（18 个文件，782 MB，`release-status.json` = `pass`，本机逐文件核对一致，密钥扫描通过）。
Word 走查截图：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r22-word/`（副本 `evidence/word/`）。

## 1. 与 r21 的区别

| 项 | r21 | r22 |
|---|---|---|
| 后端 | `pkg/s70-winfont1`（prod/s70 + 字体修复） | **prod/s111** `da2b33cb1`（主线已含字体修复 63bc59cdc） |
| 客户端 | 3fd158a8（`fix/windows-project-save-staging`） | **int-6001 `86f0afc2`**（集成线，含保存修复 3f1c82c9 和 getloadavg 修复） |
| `Xdisplay.exe` | `42A26297…`，783,930,134 字节 | `A870816A…`，814,721,503 字节 |
| 页面提示词 | v22 | v24；提示词表新增 `project_reader:v1.5`、`turn_reader:v1.0` |
| 系统字体 | 2 个 | 3 个（新增 `OPPOSans-Bold.ttf`，s104 起后端必需） |
| 严格线识图 | `.env` 写 `XDISPLAY_AI_STRICT_VISION_UPSTREAM=bailian` | 走客户端配置的上游（s111 删除了该配置项） |
| 后端热更新 | 无（更新脚本只支持 Docker） | `scripts\update\Update-BackendSource.ps1` 支持本地进程版 |

后端从 s70 到 s111 的 Python 依赖、数据库迁移、镜像构建文件都没变，本地运行时套件原样复用。

## 2. 本轮修掉的问题

| 问题 | 修法 | 在哪 |
|---|---|---|
| 客户端在 Windows 上编不过：c-407 上传时间线用了 POSIX 的 `getloadavg` | Windows 上返回 0，其他平台不变 | 客户端 int-6001 `86f0afc2`（已推送） |
| 打包机编客户端内存不足（`cc1plus: out of memory`、读系统头文件 `Invalid argument`） | 打包机上的 Docker Desktop 常驻一个月泄漏约 25 GB 提交内存；本地进程版打包不用 Docker，已停掉并卸载，C 盘空间 2.7 → 6 GB | 打包机 |
| 换后端时要手工做快照、改十几处钉 | `ops/one-click.sh backend <rev>` / `ops/host/backend-snapshot.py`：自动做快照、传到打包机、改钉、从 `app/config.py` 读提示词合同，并列出需要人处理的事项 | 打包 08e40f4 |

## 3. .29 结果

| 场景 | 结果 |
|---|---|
| 场景二：已装 **r21（上一次交付）** → 升级 r22 | `SCENARIO2_UPGRADE_PASS` **20/20 门**；r21 基线 91.5 s，升级 148.5 s，exit 0，不重启 |
| 二次启动（升级后） | 2.1 s，健康即跳过 |
| 全清 | `WIPE_CLEAN` |
| 场景一：全新安装 | `SCENARIO1_FRESH_PASS` **18/18 门** |
| 二次启动（全新后） | 2.1 s |
| Word 16 项 + 保存门 | 走查截图齐全；保存门 `SAVED bytes=145544` |
| **真实 AI 生成（s111）** | 测试 key 经剪贴板注入（不落文件）；新建工程 2201（800×480），发送"做一个设备监控首页，深色工业风"，生成、预览、应用到页面、保存成功。`evidence/ai-check-r22-s111.txt`：字体备选在、两个 OPPO 字体都已注册为系统字体、无 TCP_MAXSEG、字体不可用 0 次、WinError 10042 0 次、`preview_ready` |
| **后端热更新 s111 → s112** | `ops/one-click.sh backend-update prod/s112` 生成更新包（35 MB，几秒）；.29 上运行已安装的 `Update-BackendSource.ps1 -SourcePath <zip>`：**22 秒**完成，停服务→同步源码→起服务→健康检查通过，三服务 Running，`config\backend-hotfix.json` 记录 `da2b33cb1 → fd7c0db95`（`evidence/hot-update.txt`） |
| **真实 AI 生成（热更新后 s112）** | 同一工程再发一次，33 秒完成，`page_draft_ready`；`evidence/ai-check-r22-s112.txt` 显示运行版本为 s112，无字体或连接错误 |

客户端面板里"设计图/整工程通道当前不可用：strict_vision_model_pin_mismatch"是客户端启动时（还没配 key、后端走默认 OpenRouter 上游）拿到的状态，没有刷新；配好百炼 key 后后端实际状态是 `available=true, upstream=bailian`（日志里 6 条 mismatch 都在 17:57，配 key 之前）。

## 4. 未覆盖

- 后端热更新的三种拒绝情形（依赖变了、新迁移、新字体）只在单元测试里验证，没在 .29 上实际触发过。
- 客户端增量更新（只换客户端程序）还没做成一键流程；现有 `Update-XDisplayClient.ps1` 会强制关闭正在运行的客户端，待改。
- 172.19.103.222（Win11 Home）实装仍待安排。
