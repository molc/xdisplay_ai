# 2026-11-26 r19：本机原生运行时（无 Docker / WSL）验收与交付

**放行版本：r19**，安装包 `XDisplayAI-0.1.4-dev.exe` SHA256 `9911b0eb7474e9f18c958dcb7e994edc90e3c587b4d80bb7769e9536f66c35da`，
交付目录 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r19/`（18 个文件，834 MB，`release-status.json` = `pass`，本机逐文件核对一致）。
Word 走查截图：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r19-word/`（副本 `evidence/word/`）。

后端 prod/s70（61d37700a）与客户端 3fd158a8 与 r16 完全相同；变的只是后端在 Windows 上怎么跑。

## 1. 与 r16 的区别

| | r16（Docker） | r19（本机原生） |
|---|---|---|
| 交付 | 2.5 GB / 24 文件 | 834 MB / 18 文件 |
| 前置依赖 | Docker Desktop、WSL 内核、VC++ | 仅 VC++ |
| 虚拟化 / Hyper-V / 重启 | 需要 | 都不需要（Home 版、`hypervisorlaunchtype=Off` 的机器也能装） |
| 后端形态 | 4 个容器 | 3 个 Windows 服务：XDisplayAI-PostgreSQL（PostgreSQL 15.13 + pgvector 0.8.6）、XDisplayAI-Embedding、XDisplayAI-Backend（内嵌 Python 3.11.9，WinSW 包装） |
| Redis | 有 | 无（`store_backend=memory`） |
| 二次启动 | 3.1 s | 2.1–3.1 s |

运行时树钉在 `manifests/pins/offline-inputs.s63f.json` 的 `nativeRuntime`（tree `3b568a32…`，10007 文件）；由 `ops/nodocker/Prepare-NativeRuntime.ps1` 在 builder 上组装并冒烟（依赖导入、flock、Playwright 无头 Chromium、initdb+pgvector）。

## 2. .29 结果

| 场景 | 结果 |
|---|---|
| 场景二：已装 **r16（Docker 版，最近一次交付）** → 升级 r19 | `SCENARIO2_UPGRADE_PASS` **20/20 门**；r16 基线 206.5 s，升级 112.6 s，exit 0，不重启 |
| 　旧 Docker 数据迁移 | 升级前在旧栈 `/data` 放哨兵文件、在 `user_prefs` 插哨兵行；升级后两者都在原生数据目录 / 原生 PostgreSQL 里（`dockerDataMigrated`、`dbPreserved`）；provider key 一并迁移；旧容器全部移除（数据卷保留） |
| 　其他门 | 18001 由本包 python 监听；三服务 Running/Automatic；pgvector 0.8.6；迁移历史 3 行；客户端/Converter 四处 SHA；workspace 为 s70；prompt 合同（PAGE_HTML v22、STYLESHEET v7、打包提示词表）；配置哨兵与工程保留 |
| 二次启动（升级后） | 3.1 s，健康即跳过 |
| 全清 | `WIPE_CLEAN`（含原生服务、`C:\opt\strict-ocr`） |
| 场景一：全新安装 | `SCENARIO1_FRESH_PASS` **18/18 门**，108.9 s，exit 0 |
| 二次启动（全新后） | 2.1 s |
| Word 16 项 + 保存门 | 走查截图齐全；保存门 `SAVED bytes=145544` |

## 3. 打包层兼容与交后端线的事项

打包层（不改后端源码）：`src/runtime-native/compat/fcntl.py`（用 `msvcrt.locking` 实现 flock）、`resource.py`（setrlimit 空操作、getpagesize）；
OCR 模型放到 `C:\opt\strict-ocr\models`（代码硬编码 `/opt/strict-ocr/models`）；embedding 端口固定 8090（脚本写死）。

建议后端线排期（Linux 行为不变，仅加 Windows 分支）：
1. `app/agents/strict_local_text_geometry.py`：`resource` / `/proc` 的 Windows 分支；OCR 模型目录改为可配置。
2. `app/store/draft_archive_v8.py`：`fcntl.flock` 的 Windows 分支。
3. `scripts/embedding_http_service.py`：端口与监听地址可配置（现在 0.0.0.0:8090）。

## 4. 本轮踩的坑（都已修进代码）

- PS 5.1 给原生程序传参会弄坏带双引号的 `--format` 模板 → 改用 `docker ps -aq` + `docker inspect` JSON。
- PS 5.1 `ConvertFrom-Json` 把 JSON 数组当成一个对象送进管道 → 先赋值再枚举。
- Docker 镜像里的 pg_dump ≥ 15.14 会写 `\restrict`，psql 15.13 不认 → 导入前去掉这两行。
- 以 SYSTEM 运行的 wix.exe 不认 TEMP、把中间文件写到 C:\Windows\SystemTemp（builder C 盘仅 2.8 GB）→ `-intermediatefolder` 放到 T: 暂存目录。
- Playwright 在 Windows 启动前要用 winldd（PrintDeps.exe）校验依赖 → 随 Chromium 一起打包。
- macOS tar 会带 AppleDouble `._*`（Windows 解出不可删的 `._.`）→ 套件压缩包改用 python tarfile。
- 一键流水线：旧 run 的 DONE 标记、overlay 目录与阶段标记同名、硬链接种子带入的多余文件 —— 均已修。

## 5. 未覆盖

- 真实 AI 生成请求（需 provider key；接口健康，`strictVisionRuntime` 因无 key 报 unavailable 属预期）。
- .222（Win11 Home、Hypervisor 未运行）上的实装：r19 正是为这类机器准备的，建议下一步在那台上装一次。
