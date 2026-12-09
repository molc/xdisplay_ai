# 去 Docker：后端原生跑在 Windows 上（可行性验证，2026-11-25）

硬性要求单机部署，而 Docker Desktop 路线依赖 Hyper-V/WSL2（Home 版、`hypervisorlaunchtype`、驱动冲突都会卡住）、要重启、
还有商用许可问题。本目录是第 1 步可行性验证：**不改后端源码**，把 s70 后端（`inputs/backend/source`，61d37700a）
用内嵌 Python + 便携 PostgreSQL 在 builder VM 上裸跑起来。

## 结果（builder VM，Win11，无网络，无 Docker/WSL）

| 项 | 结果 |
|---|---|
| `xd_render_cli`（Dockerfile 里用 Qt6 编的 Linux 二进制） | Qt 5.15 MinGW 10 s 编出 `xd_render_cli.exe`，`--help` 正常 |
| Python 3.11.9 embeddable + 80 个 win_amd64/any wheel（含 onnxruntime、opencv、rapidocr、asyncpg、playwright） | 离线 `pip install` 全部成功（uv.lock 里 uvloop 本就对 win32 排除） |
| PostgreSQL 15.13 便携 zip + pgvector 0.8.6 Windows 构建 | `pg_ctl init/start` 成功，`CREATE EXTENSION vector` → 0.8.6 |
| 三条迁移 `0001_init / 0002_rag / 0003_orch_runtime` | 原样 `psql -f` 通过 |
| `uvicorn app.main:app`（`store_backend=memory`，无 Redis） | `/healthz` 200；`/api/v1/assistant/health` 200，返回与容器版一致（strict vision 因无密钥 unavailable，符合 keyless 包预期） |
| embedding-http | 原样跑 `scripts/embedding_http_service.py`（它只是 sha256 伪向量，不跑模型） |

磁盘占用（实测）：Python+依赖 551 MB、PostgreSQL zip 全量 797 MB（含 pgAdmin/StackBuilder/doc/include，正式包只带 bin+lib+share 约 150 MB）、源码 59 MB、OCR 模型 26 MB；正式包后端部分约 0.8 GB（现在是镜像 2.5 GB + Docker Desktop/WSL 0.9 GB）。

## 后端源码里真正需要 Windows 分支的地方（交后端线，不在打包层改）

1. `app/agents/strict_local_text_geometry.py`：`import resource` + `resource.setrlimit` + 读 `/proc/<pid>/status`（文本几何子进程限内存）。
2. `app/store/draft_archive_v8.py`：`fcntl.flock`。
3. `app/agents/strict_local_text_geometry.py`：`MODEL_DIRECTORY = Path("/opt/strict-ocr/models")` 硬编码（Windows 上是盘符相对路径，验证时把模型放到 `T:\opt\strict-ocr\models` 绕过；正式应改为可配置）。

验证用的是打包层垫片（`nd-run.ps1` 往 site-packages 写 `resource.py` / `fcntl.py` 空实现），**不能**作为正式交付方式。

## 还没验证的

- Playwright Chromium 离线包（浏览器求解器）：wheel 已装，浏览器二进制要在有网的 Windows 上 `playwright install chromium` 后随包带。
- 中文字体：容器里靠 fontconfig 装 OPPO Sans / SourceHan；Windows 下 Qt/Chromium 走系统字体，需要安装器把 `data/fonts` 装进系统或 `QFontDatabase::addApplicationFont`。
- 一次真实的 AI 生成请求（需要 provider key，走 `/api/v1/assistant/provider-key` 注入）。
- 以 Windows 服务方式常驻（PostgreSQL 用 `pg_ctl register`，后端用 NSSM/WinSW 或 `sc create`）。

## 用法

Mac 上准备 kit（都从公网拉，一次性）：python-3.11.9-embed-amd64.zip、get-pip.py、postgresql-15.13-1-windows-x64-binaries.zip、
vector.v0.8.6-pg15.zip、`pip download --platform win_amd64 --python-version 3.11 --only-binary=:all: -r req-win.txt`（再加 pip/setuptools/wheel 与 playwright 的依赖）、
`docker/strict-ocr/fetch_models.py` 的四个模型；放到宿主机 `/dev/shm/xdai-r6-overlay/nd/`，然后在 builder 上跑 `nd-run.ps1`
（状态在 `T:\logs\nd-status.txt`，可重入：Python 与 PostgreSQL 解包只做一次）。

坑：Windows PowerShell 的 `Start-Process -Wait` 会等整棵进程树，对 `pg_ctl start` 永远不返回——起 PostgreSQL 不能等，用 `pg_isready` 轮询；
`get-pip.py --no-index` 需要本地有 pip 的 wheel。

**2026-12-09 补记：** OCR 模型要按后端 `docker/strict-ocr/` 下**两份**清单收齐：`model-manifest.json`（4 个）和 `script-recognition-manifest.json`（`latin_PP-OCRv5_rec_mobile.onnx`、`ppocrv5-latin-mobile-rec-keys.txt`）。r19–r23 的 `ocr-models.tar.gz` 只有前 4 个，后端 OCR 校验不过（`failure=model`），设计图读不出页标题。现在 `inputs\runtime\native\ocr-models` 已补齐（树 `32a8cd93…`，10009 个文件），出包时 `Assert-NativeOcrModels` 逐个核对两份清单；重建运行时套件时把这两个文件也放进 kit。
