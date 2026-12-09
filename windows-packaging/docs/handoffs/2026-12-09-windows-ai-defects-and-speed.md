# 2026-12-09 复盘：Windows 本地版 AI 功能缺陷与出包为什么慢

写给下一次出包的人（含下一个打包 agent）。先读第 3 节的规则再动手。

## 1. 这一天发现的问题

用户的测试清单在 `~/Downloads/windows_test/readme.md`（5 项：文生页、仿真还原、素材包 480×800、草图、HTML 还原）。前几轮验收只测了安装、升级、Word 走查和单页生成，没测这 5 项，所以下面这些都是用户先撞上的。

| # | 现象 | 根因 | 只在 Windows | 修在哪 | 状态 |
|---|---|---|---|---|---|
| 1 | 上传设计图后"取不到图片"（`chat_upload.not_found`），34 张全拒 | `chat_upload_admission.py` 用 `os.open` 不带 `O_BINARY`：Windows 文本模式读 PNG 到 `0x1A` 就停，只读到 5 字节 | 是 | 后端 `318a986b2`（分支 `fix/windows-os-open-binary`） | 已修，.29 验证 |
| 2 | 计划阶段超时（`project_plan_timeout`），页标题全读不出 | 打包的 `ocr-models` 只有 `model-manifest.json` 的 4 个模型，漏了 `script-recognition-manifest.json` 的 2 个拉丁文模型，后端 OCR 自检报 `failure=model` | 打包缺陷 | 打包：运行时补齐（树 `32a8cd93`），出包加 `Assert-NativeOcrModels` | 已修，.29 验证 |
| 3 | 每页"尚未通过严格素材与原生文字预校准"（`pre_d_archive_unavailable`） | `draft_archive_v8.py` 改名后对**目录** `os.open` + `fsync`，Windows 不允许；另有同样的 `O_BINARY` 问题 | 是 | 后端 `aa5fde531` + `318a986b2` | 已修，.29 验证 |
| 4 | 每页 `core_witness_font_face_mismatch` | 客户端 `fontFaceEquivalent` 要求族名字面相同、`name` 表逐字节相同；Windows 对可变字体（OPPO Sans 4.0）和注册字体返回自己的 `name` 表、族名用另一套（"Source Han Sans CN Regular" ↔ "Source Han Sans CN"） | 是 | 客户端 `1fc6c400`（总指挥已合进 `orch/int-6001-s116`） | 已修 |
| 5 | 每页 `core_witness_clone_cleanup_failed` | 客户端读完克隆里的 `project.json` 没关文件就删整个克隆目录；Linux/macOS 能删打开的文件，Windows 不能 | 是 | 客户端 `1bbfd0e7`（关文件）+ `ce9ceae0`（删除重试） | 修好，待 .29 验证 |
| 6 | 新 key（`sk-ws-…`）设不进 .29 | `ops/dot29/Set-ProviderKey-29.ps1` 只认 `sk-[0-9a-zA-Z]+` | 测试工具 | 打包 `47632c0` | 已修 |
| 7 | 客户端面板提示"服务端版本旧"/"strict_vision_model_pin_mismatch" | 客户端只在启动时取一次健康状态，key 是之后配的 | 否（客户端行为） | 未改，关掉重开即可；留给客户端线 | 已知 |

后端两处、客户端两处修复都在分支上，等总指挥合进主干（他要求：打包改了代码走分支或留协调注，由他合）。

## 2. 为什么一天才出一个能用的包

| 原因 | 耗掉的时间 | 说明 |
|---|---|---|
| 缺陷串成一条链 | 大头 | 修好 #1 才看到 #2，修好 #2 才看到 #3……每一个都要"定位 → 改 → 重编 → 再测" |
| 客户端每次全量编译 | 每次 25 分钟 + c126 门 20 分钟 | 编译脚本编完就删中间文件，改一行也要重编 3500 个文件 |
| 只有一台打包机、一台测试机，步骤串行 | 每轮 1.5–2 小时 | 出包占打包机，验收占 .29，彼此等待 |
| 我的操作失误 | 约 1 小时 | 手工换后端时 `SOURCE_TAG` 与钉值不一致，r25 编到一半失败；`one-click.sh` 在 `pipefail` 下 grep 找不到行就**静默退出**，两次没察觉 |
| qga 输出混流 | 多次误判 | builder 上有别的任务在用 qga，返回里混进别的输出（一次把旧 `FAIL` 当成失败） |

## 3. 下一次的规则（照做）

1. **先验功能，后出整包。** 新的后端/客户端版本到手后：
   - 后端用热更新上 .29（`ops/one-click.sh backend-update <标签>`，约 20 秒）；
   - 客户端只换 exe（见第 4 节），不重装；
   - 按 `~/Downloads/windows_test/readme.md` 跑完 5 项，**5 项都过了才出整包**。
2. **出整包和 .29 验证并行。** 打包机出包的同时 .29 做验证；验证不过就作废这个包。
3. **客户端改小处用增量编译。** `ops/builder/Build-Client.ps1.tmpl` 已改为保留 `T:\work\client<tag>-build`；下一次只改几个文件时，把改动的源文件放进上一版的源码目录，在保留的编译目录里 `mingw32-make release`，几分钟出 exe。迭代时不跑 c126 门，最终包前再跑。
4. **换后端只用 `ops/one-click.sh backend <标签>`**，传标签名（如 `pkg/s116-win1`），不要手工做快照：标签、`SOURCE_TAG`、钉值必须一致。
5. **验收必须包含 5 项 AI 测试**（截图放 `~/Downloads/windows_test-截图/<项>/`），不只是安装、升级、Word。
6. **看新版本代码时专门找 Windows 雷区**（今天的 5 个都属于这几类）：
   - `os.open` 读写字节却没带 `O_BINARY`；
   - 对目录 `os.open` / `fsync`；
   - 文件还开着就删除（C++ 里 `QFile` 没 `close()` 就删目录）；
   - 比较字体族名字面或 `name` 表；
   - POSIX 专有调用（`getloadavg`、`fcntl`、`resource`、`/proc`）和写死的 `/opt/...` 路径。
7. **OCR 模型**：后端 `docker/strict-ocr/` 下两份清单的文件都要在 `inputs\runtime\native\ocr-models`，出包有检查，重建运行时套件时别再漏。
8. **one-click 的等待循环**只信时间戳最新的状态行；任何管道里的 grep 都要 `|| true`，宁可报错也不能静默退出。

## 4. 已有的快速通道

| 改了什么 | 怎么上 | 用时 |
|---|---|---|
| 只改后端 Python | `ops/one-click.sh backend-update <标签>` 生成 zip，装好的机器上 `Update-BackendSource.ps1 -SourcePath <zip>`；依赖/迁移/字体变了会拒绝并说明 | 约 20 秒 |
| 只改客户端 | 编出 `Xdisplay.exe`，客户端关闭后放进 `<数据目录>\workspace\client\`（.29 用 `Swap-Client-29.ps1`；给用户用随包的“替换客户端”脚本，会校验 SHA、客户端没关不动手） | 编译 + 1 分钟 |
| 都改了或要交付 | `ops/one-click.sh package rN --prev <上一 run> --baseline <上次交付>`，编完先拷到 `~/Downloads/…-rN-unverified/` | 约 40 分钟出包 + 约 1.5 小时验收 |

## 5. 还要做的

- 客户端：`src/scripts/update/Update-XDisplayClient.ps1` 会强制关掉客户端，改成先提示保存；“替换客户端”脚本做进安装包。
- 安装包里不变的原生运行时单独成 cab 并缓存，出包再省 10–15 分钟。
- c126 门复用正式编译的中间文件，约省 15 分钟。
- 第二台 Windows 测试机（.222 或克隆 .29），安装/升级验收和 AI 测试分开跑。
- 打包机加 CPU/内存（需用户调整虚拟机）。
