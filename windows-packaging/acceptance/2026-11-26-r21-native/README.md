# 2026-11-26 r21：真实 AI 生成在 Windows 上跑通（原生运行时）

**放行版本：r21**，安装包 `XDisplayAI-0.1.4-dev.exe` SHA256 `41952c02d8f675b971581da9e0b8028001b858f14dd4d1dad002678acb3d90fb`，
交付目录 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r21/`（18 个文件，834 MB，`release-status.json` = `pass`，本机逐文件核对一致，密钥扫描通过）。
Word 走查截图：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r21-word/`（副本 `evidence/word/`）。

r19 能装能跑，但在 Windows 上做真实 AI 生成一定失败。r21 修掉了这两处原因，并修掉了从 r19 升级时会删掉后端服务的问题。客户端 3fd158a8 与 r19 相同。

## 1. 与 r19 的区别

| 问题 | 原因 | 修法 | 在哪 |
|---|---|---|---|
| 所有 AI 请求连不上大模型（`agent.unavailable`） | 后端 .env 的 `XDISPLAY_AI_TCP_MAXSEG=1167` 让出站连接设 TCP_MAXSEG，Windows 不支持（WinError 10042） | 原生运行时写 .env 时去掉这一项；后端在未配置时不设该选项 | 打包 0021704 |
| 连上后页面渲染失败（`browser_solver.client_font.unavailable`） | OPPO Sans 4.0 是可变字体，Windows DirectWrite 只认命名实例名，`local("OPPOSans40")` 永远匹配不到 | 后端 `client_font.font_sheet` 加 `local("OPPO Sans 4.0 Regular")` 作备选；Linux / macOS 先命中第一个名字，行为不变 | 后端 d7999c2e3（开发主线分支 `fix/windows-client-font-instance`），cherry-pick 到 prod/s70 得 **5346a96d4**（分支 `pkg/s70-winfont`，标签 `pkg/s70-winfont1`） |
| 只改 app 代码时升级不更新后端源码 | 后端工作目录的种子指纹只看 `app\main.py` | 指纹加上 `SOURCE_REVISION.txt` | 打包 6649381 |
| 从 r19 升级后后端服务被删（r20 在此失败，未交付） | Burn 装完新包再卸旧包；r19 的 MSI 按普通卸载走，先停服务再调 `Remove-XDisplayAI.ps1 -UninstallServices` 删服务 | 该脚本从 Program Files 读取（此时已是新包的副本）：同一 UpgradeCode 下还登记着另一份安装时，保留服务并重新启动，只在最后一次卸载时删除 | 打包 e0518d9 |

后端版本 `pkg/s70-winfont1` 是打包标签，不是正式生产标签；两个后端分支和标签都只在本机，按后端仓库规矩由总指挥合并、推送。
字体方案没有采用"打静态字体"：OPPO 字体条款禁止改编，后端也规定字体不修改。

## 2. .29 结果

| 场景 | 结果 |
|---|---|
| 场景二：已装 **r19（最近一次交付，原生版）** → 升级 r21 | `SCENARIO2_UPGRADE_PASS` **20/20 门**；r19 基线安装 105.9 s，升级 122 s，exit 0，不重启 |
| 　数据保留 | 升级前在原生数据目录放哨兵文件、在 `user_prefs` 插哨兵行；升级后都在 |
| 　其他门 | 三服务 Running/Automatic；18001 由本包 python 监听；pgvector 0.8.6；迁移历史；客户端/Converter 四处 SHA；workspace 为 5346a96d4；prompt 合同；配置哨兵与工程保留 |
| 二次启动（升级后） | 2.1 s，健康即跳过 |
| 全清 | `WIPE_CLEAN` |
| 场景一：全新安装 | `SCENARIO1_FRESH_PASS` **18/18 门** |
| 二次启动（全新后） | 2.1 s |
| Word 16 项 + 保存门 | 走查截图齐全；保存门 `SAVED bytes=145544` |
| **真实 AI 生成**（全新安装后，原装字体，无任何手工改动） | 测试 key 经剪贴板注入（不落文件）；新建工程 2101（800×480），发送"做一个设备监控首页，深色工业风"，生成成功、预览正常、应用到页面并保存。后端日志：`llm_succeeded` 1 次、`preview_ready` 1 次、字体不可用 0 次、WinError 10042 0 次（`evidence/r21-ai-check.txt`、`evidence/ai/`） |

## 3. 测试脚本调整（ops，仅 .29 验收用）

- 升级场景支持原生基线：哨兵直接写原生数据目录和数据库，基线状态用原生检查读取；原生基线下重新安装原生后端即视为"拒绝仅健康检查跳过"。
- `XDISPLAY_AI_TCP_MAXSEG` 列入安装器托管键（原生运行时有意删除），不再算作用户配置丢失。

## 4. 未覆盖

- 后端改动只在 macOS 上跑了单测（引用字体模块的 109 个测试文件：2018 通过，22 失败；这 22 个在未改代码上同样失败）；Linux 上未跑，按改法 Linux 行为不变。
- .222（Win11 Home、Hypervisor 未运行）上的实装仍待安排。
