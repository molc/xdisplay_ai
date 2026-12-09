# Windows 离线安装包：打包总结与出包交接（2026-12-05）

写给下一个负责出包的 agent。读完这一篇就能出包；细节再按文中链接去查。

## 0. 现状一句话

最近一次交付是 **r23**（2026-12-09）：0.1.4，后端 s115 + 配套客户端，后端以**本机原生进程**运行（无 Docker / WSL / Hyper-V），在 .29 上通过了从 r22 升级、全新安装、Word 16 项与保存门、用真实百炼 key 的 AI 生成。
验收记录：`acceptance/2026-12-09-r23-native/README.md`（上一次 r22 另验证了后端热更新 s111 → s112，见 `acceptance/2026-12-08-r22-native/README.md`）。

| 项 | 值 |
|---|---|
| 交付目录 | 用户 Mac `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r23/`（18 个文件，783 MB）；宿主机 `/dev/shm/xdai-deliver-r23` |
| 安装包 SHA256 | `7d676e84823a40bae350a2e8df41d380e4c3dc323d7308d0eaa07140b07b26c6` |
| 后端 | **prod/s115** `1d64d603a`（主线，已含 Windows 字体修复） |
| 客户端 | `Xdisplay.exe` SHA `C9E13248…`，825,478,174 字节，源码 `pkg/int-6001-s115-win` `9ea5c35d`（= `orch/int-6001-s115` + Windows `getloadavg` 修复） |
| 原生运行时 | 树 sha `3b568a32…`，10007 个文件，844 MB，钉在 `manifests/pins/offline-inputs.s63f.json` 的 `nativeRuntime` |

"s63f" 只是这条打包线的历史名字，实际后端是 s70 系列，不必在意。

## 1. 先读什么

1. 本文。
2. `ops/README.md`：日常重打包手册（§0a 一键打包、§2 换客户端、§3 换后端）。§3 里的镜像、标签是 Docker 时代的写法，原生模式下只需看本文 §5。
3. `acceptance/2026-12-08-r22-native/README.md`（最新）、`acceptance/2026-11-26-r21-native/README.md`、`acceptance/2026-11-26-r19-native/README.md`：最近几轮改了什么、怎么验的。
4. `docs/handoffs/2026-11-26-backend-windows-client-font.md`：字体问题的来龙去脉。
5. `ops/nodocker/README.md`：原生运行时套件怎么组装（依赖没变就不用动）。

`NEXT_SESSION_HANDOFF.md`、`PACKAGING_RUNBOOK.md`、`ONE_CLICK_PACKAGING_GUIDE.md` 是 Docker 时代的文档，只作历史参考。

## 2. 环境与硬规则

| 机器 | 用途 | 怎么用 |
|---|---|---|
| 本机 Mac | 控制端，仓库 `~/Documents/tricolor_work/xdisplay_ai`（打包）、`…/ai-orchestration-page-engineering-unified`（后端）、`…/xdisplay`（客户端） | 本机没有 pwsh，PowerShell 只能在 builder / .29 上跑 |
| 宿主机 `root@172.19.103.18` | libvirt、HTTP 分发、驱动 .29 | ssh 免密；ops 脚本同步在 `/dev/shm/xdai-ops/`；**根分区几乎满（剩约 2.6 GB），别往 / 写大文件，用 /dev/shm** |
| builder `win11-wsl2-builder` | 编客户端、编安装包 | `python3 /dev/shm/xdai-ops/host/qga.py win11-wsl2-builder <x.ps1>`（SYSTEM，单次 180 s，长任务用 Start-Process + `T:\logs`）；源码树 `T:\source-e2e27dd8\windows-packaging`；T 盘要留 ≥ 12 GiB |
| 测试机 .29（172.19.103.29） | 验收 | 只能经宿主机 Xvfb `:29` 上的 RDP 窗口用 xdotool 驱动：`host/run29p.sh`（非提权）、`host/launch-elev.sh`（提权并点 UAC）、`host/x29.sh`（点击 / 截图）；共享目录 `/tmp/xdisplay29-rdp-results/xdai` = .29 上的 `\\tsclient\results\xdai`；放过去的 .ps1 必须是 **UTF-8 带 BOM** |

硬规则：

- **密钥不进任何文件、提交、日志、记忆或安装包。** 测试用的百炼 key 由用户提供，只经剪贴板注入（§4.3）。安装包出厂不带任何 key，构建时有密钥扫描。
- .29 上可能有人在用：有一个装着演示脚本和 key 的终端窗口被最小化。**不要截它**；截到了立即删本地和宿主机上的截图。
- 客户端最大化时**不要发 Win+R**（会打到客户端里）。先点最小化（1519,20）。
- **不要强杀客户端**（有保存提示）。关窗口点 ×，在"是否保存工程"里点确定。
- .29 的拼音输入法会吃掉 xdotool 打的字母，所以所有命令都经剪贴板粘贴（run29p / launch-elev 已处理）。
- 后端、客户端仓库的规矩：开发分支只提交，合并进主线由总指挥做。

## 3. 原生运行时是什么

`manifests/bundle.json` 里 `runtime.mode = "native"`。安装后：

| 服务 | 内容 | 端口 |
|---|---|---|
| XDisplayAI-PostgreSQL | PostgreSQL 15.13 + pgvector 0.8.6（`pg_ctl register`） | 127.0.0.1:55432（被占用时自动换，写进 `runtime.env` 的 `NATIVE_POSTGRES_PORT`） |
| XDisplayAI-Embedding | 内嵌 Python 跑 `scripts\embedding_http_service.py`（WinSW 包装） | 8090（后端脚本写死） |
| XDisplayAI-Backend | 内嵌 Python 3.11.9 跑 uvicorn `app.main:app`（WinSW 包装） | 127.0.0.1:18001 |

- 程序在 `C:\Program Files\XDisplayAI\runtime\`；数据、工作目录、日志在 `C:\ProgramData\XDisplayAI\`；OCR 模型复制到 `C:\opt\strict-ocr\models`（后端写死的路径）。
- `store_backend=memory`，没有 Redis。
- 安装器强制写进后端 `.env` 的项在 `src/scripts/common/NativeRuntime.ps1` 的 `Get-NativeBackendEnvForceEntries`；删除的项在 `Get-NativeBackendEnvDropKeys`（`XDISPLAY_AI_REDIS_URL`、`XDISPLAY_AI_TCP_MAXSEG`）。
- 后端在 Windows 上缺的 POSIX 模块由打包层补：`src/runtime-native/compat/fcntl.py`、`resource.py`。
- 字体装成系统字体（`C:\Windows\Fonts` + 注册表），见 `Install-NativeBackend.ps1` 的 `Install-NativeFonts`。
- 从 Docker 版（r16 及以前）升级会导出旧容器的 `/data` 和数据库行再导入原生 PostgreSQL。
- 原生运行时套件由 `ops/nodocker/Prepare-NativeRuntime.ps1` 在 builder 上组装到 `inputs\runtime\native`。**后端 `pyproject.toml` / `uv.lock` 不变就不用重做**（s70 到 s104 都没变）。

## 4. 出包流程

### 4.1 换客户端（客户端二进制变了才做）

```bash
cd ~/Documents/tricolor_work/xdisplay_ai/windows-packaging
ops/host/pack-client.sh ~/Documents/tricolor_work/xdisplay <commit> /tmp/client-<commit8>.tar.gz
ops/one-click.sh client <commit8> /tmp/client-<commit8>.tar.gz      # 50–70 min，最后在 builder 上跑 c126 工程保存测试（Windows 客户端门）
ops/host/pin-client.py --sha <sha> --bytes <bytes> --git-tip <commit8> --branch <分支> --note '<原因>'
git commit -am 'pins: client …'
python3 ops/host/word-fix-guard.py --check <commit>                    # Word 修法守卫：红就停，黄要在 .29 抽查相应 Word 项
```

### 4.2 打包 + 验收 + 交付（全程无人值守，约 2–2.5 小时）

```bash
ops/one-click.sh package r24 --prev r23 --baseline r23 --reason '<为什么出这个包>'
```

- `--prev`：上一个 run（builder 源码树当前等于它；增量上传的种子）。
- `--baseline`：场景二先装哪个包再升级。**必须是上一次真正交付的包**，现在是 r23。
- 阶段标记在 `~/.xdai-oneclick/<run>/`，中断后重跑同一条命令从断点继续。只改了 `ops/dot29` 模板时，删掉 `sync_ops` 和 `render` 两个标记再重跑即可，不用重新编译。
- 打包仓库有未提交的跟踪改动会拒绝运行（`ops/` 和 `acceptance/` 除外）：先提交。
- 依次做：overlay 同步 + builder 单测 → 编译 → 回传校验 → **先给包**（拷到 `~/Downloads/…-<run>-unverified/`，带 `NOT_READY.txt`，用户要求编完就给）→ .29 升级场景 → 二次启动 → 全清 → 全新安装 → 二次启动 → Word 走查与保存门 → 证据放行 → 拷到 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-<run>/`，并逐文件比对先给的那份（`EARLY_COPY_IDENTICAL`：安装程序、MSI、cab 必须逐字节一致，只允许放行标记和钉文件时间戳不同）。
- 客户端分支选择：后端提测 sNNN 时，客户端用总指挥的 `orch/int-6001-sNNN`（上线脚本里会写"客户端不用换 / 要换"）；先查它是否已含 int-6001 上的 Windows 修复（`git merge-base --is-ancestor`），缺就建 `pkg/int-6001-sNNN-win` cherry-pick 后编。

验收标准（用户定的，每次都要）：从上一次交付的包升级、全新安装、Word 16 项（`~/Downloads/莫工AI体验.docx`）与保存门、**真实 AI 生成**，最后写一份总结。

### 4.3 真实 AI 生成（one-click 之后手工做）

1. 向用户要测试 key，让用户把 key 复制到 Mac 剪贴板。
2. 客户端先最小化；把 `ops/dot29/Set-ProviderKey-29.ps1`、`ops/dot29/Check-AI-29.ps1` 放到共享目录，然后：

```bash
ssh -n root@172.19.103.18 'bash /dev/shm/xdai-ops/host/run29p.sh "xdai\\Set-ProviderKey-29.ps1" 6 key'
pbpaste | ssh root@172.19.103.18 'DISPLAY=:29 xclip -selection clipboard -i >/dev/null 2>&1'   # key 只走管道，不落文件
ssh -n root@172.19.103.18 'cat /tmp/xdisplay29-rdp-results/xdai/provider-key.txt'            # 期望 SAVED configured=True masked=sk-…
ssh -n root@172.19.103.18 'printf x | DISPLAY=:29 xclip -selection clipboard -i >/dev/null 2>&1'   # 清剪贴板
```

3. 客户端（1600×900 坐标）：开始页"新建工程"(725,191) → 分辨率下拉 (685,343) 输 8 回车（800×480）→ 工程名 (685,239) → 确定 (1080,517) → AI 工作区 (1419,85) → 示例提示"做一个设备监控首页，深色工业风"(1430,413) → 发送 (1369,844)，约 1–2 分钟出结果 → "应用到当前页"（预览下方的蓝色按钮）→ 保存 (36,85)。
4. 最小化客户端后用 `launch-elev.sh` 跑 `Check-AI-29.ps1`，看 `ai-check.txt`：`fontFallbackPresent=True`、`tcpMaxsegInEnv=False`、`clientFontUnavailable=0`、`winerror10042=0`、`llmSucceeded≥1`。
5. 截图和 `ai-check.txt` 放进 `acceptance/<日期>-<run>/evidence/`，提交前 `grep -rE "sk-[0-9a-zA-Z]{12,}"` 确认没有 key。

### 4.4 只改了后端源码：热更新，不出包（r22 起）

```bash
ops/one-click.sh backend-update prod/sNNN        # 生成 ~/Downloads/XDisplayAI-backend-prod-sNNN.zip（约 35 MB，几秒）
```

在已安装的机器上（管理员）运行：

```
powershell -ExecutionPolicy Bypass -File "C:\Program Files\XDisplayAI\scripts\update\Update-BackendSource.ps1" -SourcePath <zip 路径>
```

它停后端和 embedding 服务、把源码同步进 `C:\ProgramData\XDisplayAI\workspace\backend`（`.env` 和用户数据不动）、重启服务并做健康检查，记录写到 `config\backend-hotfix.json`。.29 实测 22 秒。
遇到三种情况会拒绝并说明原因，这时要出完整包：`pyproject.toml` / `uv.lock` 变了、有新的数据库迁移、`data/fonts` 里有还没装成系统字体的字体。
在 .29 上测：把 zip 放到共享目录命名为 `XDisplayAI-backend.zip`，用 `launch-elev.sh` 跑 `ops/dot29/Hot-Update-29.ps1`，结果在 `hot-update.txt`。

## 5. 换后端版本要改什么（原生模式）

**r22 起用一条命令：**

```bash
ops/one-click.sh backend prod/sNNN     # 做快照 → 传到 builder 换掉 inputs\backend\source（旧的备份到 T:\backup）→ 改钉与提示词合同
git diff                               # 看改动和每一行 NEEDS A PERSON，处理完提交
ops/one-click.sh package rN --prev <上一个 run> --baseline <上一次交付>
```

`ops/host/backend-snapshot.py pin` 从后端 `app/config.py` 读提示词合同，改掉所有钉版本、标签、提示词的地方；它会列出改钉解决不了的事：Python 依赖变了（要重做原生运行时套件）、新迁移、安装器还没装的字体、后端删掉的配置项。下面是它替你做的事，出问题时手工对照用：


1. **做源码快照**，放到 builder 的 `T:\source-e2e27dd8\windows-packaging\inputs\backend\source\`（先整体备份旧的）：
   - `git archive <rev>` 的 `app config data db docker scripts` 加根目录文件；
   - `external/xdisplay` 子模块工作树（gitlink 目前仍是 `0c657ad3`，没变就沿用旧快照里的）；
   - `data/fonts/` 里的字体（**不进 git**）：`OPPO Sans 4.0.ttf`、`SourceHansCN.otf` 沿用旧快照；s104 起还要 `OPPOSans-Bold.ttf`，与客户端 `res/OPPOSans-Bold.ttf` 逐字节相同；
   - `SOURCE_REVISION.txt`（40 位 hex + 换行）、`SOURCE_TAG.txt`、`SOURCE_SUBMODULE.txt`。
   - 只改了一两个文件时，可以像 r20 一样只替换那几个文件和两个 SOURCE 文件（备份在 `T:\backup\`）。
2. **改钉**：`manifests/pins/offline-inputs.s63f.json` 的 `backend.requiredRevisionPrefix/Full/requiredTag/appTree`；`src/scripts/common/InstallerCorrectness.ps1` 的 `Get-ApprovedBackendRevisionPrefix/Full/Tag`；`tests/Test-S63fPackagingContract.ps1`、`tests/Test-UpgradeFromHealthyOlderBackend.ps1` 里同样的常量；`ci/Common.ps1`、`Install-BackendPayload.ps1` 里的 Docker 伴随标签（Docker 模式已休眠，跟着替换即可）。参考提交 `6649381`。
3. **提示词合同**：后端改了 `app/config.py` 的 prompt 版本，就要改安装器里的合同常量（`InstallerCorrectness.ps1` 的 `Get-S63fSettingsDefaultPromptVersionTable` 等、`src/scripts/update/PromptPinMigration.ps1` 的注册表、`manifests/pins` 的 `promptPins`）和 .29 模板里的 prompt 门（`ops/dot29/templates/*.tmpl` 搜 `effectivePageHtmlV22`）。单测会指出漏改的地方。
4. **配置模板**：`src/templates/env/backend.env.tmpl`；后端删掉的配置项加进 `Get-RetiredBackendEnvKeys`。后端设置是 `extra="ignore"`，多余的键不影响运行，但合同测试会断言。
5. **检查依赖**：`git diff <旧> <新> -- pyproject.toml uv.lock Dockerfile docker/ db/ scripts/embedding_http_service.py`。有变化就要重做原生运行时套件（`ops/nodocker/`）和/或追加迁移 SQL。
6. **检查 Windows 兼容**：新增代码里有没有 `fcntl`、`resource`、`os.fork`、`os.killpg`、`preexec_fn`、`signal.SIGKILL`、`/proc`、`/opt`、`/tmp` 等；有就要后端加 Windows 分支，或打包层补兼容。

## 6. s104 之后出包要处理的事（r22 已全部处理，留作记录）

2026-12-05 评估：后端从 s70 到 s104 共 2261 个提交，依赖、镜像、迁移、embedding 脚本都**没变**，没有新增 Linux 专用调用，原生运行时套件可原样复用。客户端主程序没有新增 Qt 模块或外部进程，Word 修法守卫通过（287 个冻结资源 0 漂移；8 个受保护文件被 AI 功能改过，修法行都在）。客户端集成线注明"配后端 s104"，两边要一起升级。

| # | 问题 | 不处理的后果 | 怎么做 |
|---|---|---|---|
| 1 | ~~客户端 Windows 保存修复不在集成线上~~ **已解决**：2026-12-05 推进 `codex/int-6001`（`3f1c82c9`） | — | 用 int-6001 `3f1c82c9` 或之后的提交编客户端即可；`one-click.sh client` 里的 c126 门会在 Windows 上复核 |
| 2 | ~~后端字体修复没合进主线~~ **已解决**：2026-12-05 在主线上重做并推进 `codex/page-engineering-redesign`（`63bc59cdc`） | — | 用包含 `63bc59cdc` 的后端版本即可。prod/s104 本身**不含**它：若必须打 s104，cherry-pick `63bc59cdc` |
| 3 | ~~粗体字体~~ **r22 已处理**：s104 新增**必需**的粗体字体 `OPPOSans-Bold.ttf`，`DRAW_JS` 要求所有字面都加载成功 | 缺这个字体时整次生成失败 | `Install-NativeFonts` 加第三项（`OPPOSans-Bold.ttf`，注册名如 `OPPO Sans Bold (TrueType)`）；快照 `data/fonts/` 补这个文件 |
| 4 | ~~提示词与配置合同~~ **r22 已处理**：提示词与配置合同变了：`PAGE_HTML` v22→**v24**，样式表仍 v7（v8 只登记），新增代理 `project_reader:v1.1`；严格线识图改走客户端配置的上游，删除了 `XDISPLAY_AI_STRICT_VISION_UPSTREAM/BASE_URL/API_KEY` | 构建单测和 .29 的 prompt 门不过 | 按 §5 第 3、4 步更新常量、模板、退役键和 .29 门 |

**长期规则（用户 2026-12-05）**：打包时发现 Windows 本地版必须改、且不影响 Linux / macOS 行为的后端或客户端缺陷，直接在后端主线 `codex/page-engineering-redesign` 或客户端集成线 `codex/int-6001` 上修好并推送（TDD、跑受影响的测试、提交信息带来源、只快进推送），不要每次打包再补。会改变 Linux 行为或业务逻辑的，仍交总指挥。

另外两点照旧有效：后端仍会设 `TCP_MAXSEG`，打包层删配置的做法继续需要；`fcntl` / `resource` 仍是原来两处，兼容模块继续覆盖。

预警：后端 `codex/html-project-input`（HTML 工程输入，已暂停，未进生产）的 `app/html_input/admission.py` 用 `preexec_fn` 和 `os.killpg(..., SIGKILL)` 跑隔离子进程，这两个在 Windows 上直接报错。该功能一旦进生产，Windows 上导入 HTML 包会失败，需要后端加 Windows 分支（例如 `CREATE_NEW_PROCESS_GROUP` + 作业对象）。

## 7. 本轮踩过的坑（都已修进代码，别再踩）

| 坑 | 修法 / 位置 |
|---|---|
| Windows 不支持 `TCP_MAXSEG`（WinError 10042），所有大模型连接失败 | 原生 `.env` 删掉该项（`Get-NativeBackendEnvDropKeys`） |
| OPPO Sans 4.0 是可变字体，DirectWrite 只认实例名 | 后端加 `"OPPO Sans 4.0 Regular"` 备选。不要打静态实例：OPPO 许可禁止改编 |
| 后端工作目录种子指纹只看 `app\main.py`，只改 app 代码的升级不会更新源码 | 指纹加 `SOURCE_REVISION.txt`（`Get-WorkspaceFingerprintRelativePaths`） |
| Burn 先装新包再卸旧包，旧 MSI 走普通卸载，会停掉并删掉新包刚建的服务（r20 失败的原因） | `Remove-XDisplayAI.ps1 -UninstallServices` 在同一 UpgradeCode 下还登记着另一份安装时保留并重启服务 |
| PS 5.1：给原生程序传带双引号的参数会坏；`ConvertFrom-Json` 把数组当一个对象；`Start-Process -Wait` 等 `pg_ctl start` 永不返回；`$args` 是自动变量；原生 stderr 在 `Stop` 下变异常 | 见 `Install-NativeBackend.ps1` 的写法 |
| 以 SYSTEM 跑的 wix.exe 不认 TEMP，写满 C 盘 | `-intermediatefolder` 放 T 盘 |
| 内嵌 Python 的 `._pth` 让 `python -c` 不认当前目录 | 探测脚本里 `sys.path.insert(0, '.')` |
| Docker 版 pg_dump ≥ 15.14 写 `\restrict`，psql 15.13 不认 | 导入前去掉这两行 |
| macOS tar 带 `._*` 文件 | 套件用 python tarfile 打包 |
| builder 上 Docker Desktop 常驻一个月泄漏约 25 GB 提交内存，C 盘只剩约 2.5 GB、页面文件长不了，编客户端时 cc1plus 报 `out of memory` 或读系统头文件报 `Invalid argument`（2026-12-08） | 原生模式打包不用 Docker：停掉 builder 上的 Docker Desktop 和 `com.docker.service`（服务已是手动启动）。编客户端前用 `Get-CimInstance Win32_OperatingSystem` 看 `FreeVirtualMemory`，低于约 8 GB 就先查谁占着 |
| .29 测试脚本原本只假设 Docker 基线 | `Upgrade.ps1.tmpl` 已支持原生基线；`XDISPLAY_AI_TCP_MAXSEG` 已列为托管键 |

## 8. 代码与分支在哪

| 仓库 | 分支 / 标签 | 内容 |
|---|---|---|
| `molc/xdisplay_ai` | `main` | 打包代码、钉、验收记录、本文 |
| `molc/ai_orchestration` | `codex/page-engineering-redesign` 含 `63bc59cdc` | 字体修复（主线，2026-12-05 起） |
| 同上 | `pkg/s70-winfont`、标签 `pkg/s70-winfont1`（5346a96d4） | prod/s70 + 字体修复，r21 用的后端；`fix/windows-client-font-instance` 是它的旧开发分支 |
| `molc/xdisplay` | `codex/int-6001` 含 `3f1c82c9` | Windows 工程保存修复（集成线，2026-12-05 起） |
| 同上 | `fix/windows-project-save-staging`（3fd158a8） | r16–r21 用的客户端源码 |

打包仓库里与原生运行时相关的主要文件：`src/scripts/common/NativeRuntime.ps1`、`src/scripts/install/Install-NativeBackend.ps1`、`src/scripts/install/Bootstrap-InstalledPayload.ps1`、`src/scripts/uninstall/Remove-XDisplayAI.ps1`、`src/wix/msi/Product.wxs`、`src/wix/bundle/Bundle.wxs`、`ci/stage-payload.ps1`、`ci/CachedRelease.ps1`、`tests/Test-NativeRuntime.ps1`、`ops/nodocker/`、`ops/one-click.sh`、`ops/dot29/templates/`。

## 9. 还没做的

- **安装路径可选（已写好，待随 r24 出包验收）**：安装界面开了"选项"页可改安装目录（命令行 `InstallFolder=D:\XDisplayAI`）。全新装在 Program Files 下时数据仍在 `C:\ProgramData\XDisplayAI`；装到别处时数据放 `<安装目录>\data`；已有数据的机器数据永远不搬。升级时 MSI 强制沿用已装目录。安装目录权限锁成 Program Files 那套（SYSTEM / 管理员完全控制，Users 只读执行），自定义位置的数据目录复制 ProgramData 的权限。builder 上用样例安装包验证过（自定义目录、升级换目录被拒、卸载、默认目录、权限），单测 134 通过；r24 验收时要在 .29 上额外做一次装到非 C 盘目录的全新安装 + 真实 AI。

- 172.19.103.222（Win11 Home，Hypervisor 未运行）上实装一次原生包。只有 SMB 管理共享可用，需要现场有人运行安装程序。
- 后端字体修复只在 macOS 上跑过单测（相关 109 个测试文件 2018 通过，22 个失败在未改代码上同样失败），Linux 上没跑。
- 后端线排期项（不阻塞出包）：`strict_local_text_geometry.py` 的 Windows 分支与 OCR 模型目录可配置；`draft_archive_v8.py` 的 flock Windows 分支；embedding 端口可配置；HTML 输入隔离子进程的 Windows 分支。
- 客户端小改动的快速通道（r22 后待做）：打包机保留客户端编译目录做增量编译（现在每次从头编约 25 分钟）；`Update-XDisplayClient.ps1` 现在会强制关闭正在运行的客户端，要改成先提示保存并关闭；再加一个类似 `backend-update` 的客户端更新命令。
- 缩短出包时间（待试）：c126 保存测试复用正式编译的中间文件（约省 15 分钟）；不变的原生运行时单独成 cab 并缓存复用（约省 10–15 分钟）。
- 后端热更新的三种拒绝情形只在单元测试里验证过，没在 .29 上实际触发。
