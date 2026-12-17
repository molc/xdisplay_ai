# Windows 包：r30–r34（s117–s126）的打包流程与踩过的坑（2026-12-17）

写给接手 Windows 打包线的 agent。先读 `docs/handoffs/2026-12-05-packaging-summary.md`（原生运行时、出包流程、r30 之前的坑）和 `ops/README.md`（一键打包、环境拓扑），本文只补 r30 之后的东西。最近一次交付是 **r34 = s126**：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r34/`，验收记录在 `acceptance/2026-12-16-r34-s126/`。

## 1. 一轮出包怎么走（照做即可）

1. **拿坐标**：总指挥在协调注里留一行后端标签（`prod/sNNN`）和客户端分支 / 提交。
   - 协调注：后端仓 `codex/page-engineering-redesign` 上的 `docs/superpowers/handoffs/2026-12-01-orchestrator-to-cursor-coordination.md`。
   - 协调注可以直接推主干，只限这个文件；代码一律走分支，由总指挥合。
2. **后端**：`ops/one-click.sh backend prod/sNNN`。它做快照、传到 builder，再用 ast 改钉和提示词契约。然后提交钉（例：`7d3fb34`）。
   - 依赖、迁移、字体没变时，`.29` 上可以先用 `backend-update` 热更新做预检，不用出包。
3. **客户端**：在 builder 上增量编译，不要从头编（约 25 分钟）。
   - 源码树 `T:\work\xdisplay-57b0b82e`，编译目录 `T:\work\client57b0b82e-build`。
   - 只上传变了的文件，再用 `cmd /c` 跑 `qmake` + `mingw32-make`。
   - **这棵源码树每轮都被推进**：要从「上一轮钉住的客户端提交」开始 diff，不要从分支起点。
   - 编完把 `Xdisplay.exe` 的 SHA / 字节数写进钉，单独提交（例：`90cb424`）。
4. **出包**：`ops/one-click.sh … --prev rNN --baseline rNN`。
   - `--prev` 是上一轮的 run；`--baseline` 是上一次真正交付给用户的包，下一轮写 `--prev r34 --baseline r34`。
   - 阶段依次为：sync_ops → overlay → build → upload → early → render → stage → upgrade → steady → wipe → fresh → steady → word → release → deliver。
5. **早交付**：build 一结束，把包放进 `~/Downloads/…-rNN-unverified` 先给用户。最终包必须和它逐字节相同（`EARLY_COPY_IDENTICAL`）。
6. **验收门槛**（用户定的，每轮都要过）：
   - 从上一次交付的包升级；
   - 清空后全新安装；
   - Word 16 项走查 + 存盘门；
   - 装好的包上跑 `~/Downloads/windows_test/readme.md` 的 5 项，截图放 `~/Downloads/windows_test-截图/rNN-sNNN/`。
   - 提测邮件里的项**由用户自己测**；打包线只跑 windows_test。
7. **发现业务问题只列不改**：写进 `acceptance/<日期>-rNN-sNNN/README.md`，再在协调注里留一节给总指挥。
   - 例外：只在 Windows 上出现、对 Linux 无影响的修复，开分支推上去，在协调注里说一句，由总指挥合。
   - 提合并前，后端先过测试数棘轮（新测试并入同族文件），客户端先跑 `scripts/check_code_rules.sh`。

## 2. 这几轮踩过的坑

### 打包 / builder

| 坑 | 怎么办 |
|---|---|
| **运行时目录里多放一个文件，整包被拒**：r34 把 `native-runtime.json.bak-pre-lama` 备份放在 `inputs/runtime/native` 里，build 报 "does not match its native-runtime.json (10011 files)" | 运行时树按哈希、文件数、字节数钉死。备份一律放 `T:\backup\…`，绝不放在运行时目录里。 |
| **work root 不覆盖**：失败后重跑报 "Work root already exists … never overwrite" | 把失败的 `T:\work\014-s63f-<commit8>-rNN` 改名（例：加后缀 `-failed-…`）再跑。T 盘空间紧，用完要清。 |
| **one-click 静默退出**：r34 先在 sync_ops 死过一次，后来又在 `[skip] sync_ops` 之后、读 builder 基点提交那一步死（pipefail 下 `head -1` 管道失败） | `830e7c0` 已修（`… \|\| true` 并打印错误）。再遇到静默退出，就看最后一个 `[phase]` 之后是哪条管道。可以用 `--base <commit>` 跳过读取。 |
| **手动跑 sync_ops 时 `OPS` 为空**，会把 `/host`、`/builder`、`/dot29` 拷到宿主机根目录 | 别手动跑这一步。真拷了就核对创建时间，只删自己拷出来的那三个目录。 |
| **s126 的补底模型不在 git 里**（`lama_fp32.onnx`，208 MB，sha `1faef530…`，来自 .21 `/mnt/ai_orchestration/data/models/`）；后端缺它时**不报错**，悄悄退回旧填法 | 已放进运行时 `ground-models\`，安装时写 `XDISPLAY_AI_STRICT_GROUND_MODEL_PATH`。`CachedRelease.ps1` 的 `Assert-NativeGroundModel` 拿后端 `WEIGHTS_SHA256` 核对，对不上不出包。换后端版本时留意 `strict_ground_model.py` 里的 sha 有没有变。 |
| **重做的临时脚本被清掉**：scratchpad / `/tmp` 里的东西会没 | 长期要用的放持久位置：提示词在 `~/.xdai-oneclick/prompts/t1..t3-prompt.txt`，增量编译脚本在宿主机 `/dev/shm/xdai-r6-overlay/`。 |
| **中文安装目录**（r30）：PostgreSQL 不认非 ASCII 路径 | 已用 ASCII junction 解决，见 r30 的验收记录。改安装 / 升级脚本时别弄坏这一点。 |

### key 与模型

| 坑 | 怎么办 |
|---|---|
| **测试 key 绝不能落地**：仓库、包、日志、记忆、任何文件都不行 | 只能经剪贴板注入：从对话记录里取，`xclip` 进 `:29` 的剪贴板，再粘到客户端设置或 `Set-ProviderKey-29.ps1`，用完 `printf x \| xclip` 清掉剪贴板。查看是否已配用 GET `/api/v1/assistant/provider-key`（只回打码后的值）。 |
| **客户端把 key 存在本地（HKCU QSettings），不会重发给后端**。全新安装后后端没有 key，health 回 `strict_vision_model_pin_mismatch`，界面显示「服务端版本旧」 | 在客户端设置里保存一次 key（设置图标在 1517,146）。客户端修复 `d817318b` 已经让保存后重新读 health。 |
| **key 失效**：上游回 401 `invalid_api_key`，面板却说「这句话没能读懂」 | 用 curl 直接打 dashscope 一次就能分清是 key 的问题还是业务问题（单号 30-800 在改提示文字）。`qwen-turbo` 会 429，应用不用它，别拿它判断 key。 |
| **包里不写任何模型键**：安装 / 升级会把旧的模型键从 `.env` 删掉（`Get-RetiredBackendEnvKeys`），模型全走后端代码默认，与 .21 一致 | 客户端选百炼时，各角色按 `config.py` 里的 `bailian_llm_model_*` 取；选 openrouter 时按 `llm_model_*` 取。比如 `screen_reader` 用 `turn_reader` 槽：百炼是 `qwen3.8-max`，openrouter 是 `qwen/qwen3.8-max-0902`。和 .21 结果不同时，先比两边的上游。 |
| **同一屏、同一模型会直接复用存档的回答**（`ArchivedCaller`，日志里是 `strict_hifi.answer_archive policy=reuse`）：在同一台机器上重跑，读屏「用时 0 秒」，模型根本没被调用 | 想看模型重新回答，要换模型槽或清掉对应的 `draft_archive\plans\answer_*.json`（先备份）。2026-12-17 在 r34 上重跑 HTML 就是这个情况：结果和前一天完全一样（22 页、1 个变量）。 |

### .29 驱动（xdotool + RDP）

| 坑 | 怎么办 |
|---|---|
| **重连 RDP 会把正在用的人踢下线**（用户自己常在 .29 上亲测） | `restart-rdp29.sh` 之前先问用户。用户的工程（如「仿真-1」「341」）别关、别改；要新建工程就开自己名字的。 |
| **客户端最大化时不要发 Win+R**（`run29p.sh` / `launch-elev.sh` 都用 Win+R），否则粘贴的命令可能进到客户端里 | 先点 1519,20 把客户端最小化，再跑脚本。 |
| **点击打到了别的窗口**：开着两个客户端窗口时，看着是 A 窗口，点击却落到 B 窗口，菜单「没反应」 | 悬停任务栏的客户端图标（913,876 或 979,876），点缩略图切到要用的窗口，再操作。 |
| **「你已在其他设备上登录」弹窗**：账号会话被别处顶掉 | 点「确定」，再点登录框的 ×，**不用登录**，客户端照常可用。不要用用户的账号登录。 |
| **工程名必须唯一**：已有同名文件夹（如 `t1`）时，新建对话框不关、也不报错 | 每轮用新名字，例如 `s126-t1…t5`、`s126-t5r`。 |
| **settings 图标位置**：结果页上 1547,146 是「总览」，不是设置 | 设置图标在 1517,146。key 输入框约在 1325,400，「保存配置」约在 1345,460。 |
| **.29 上的脚本必须带 UTF-8 BOM**，中文路径不能经 xdotool 打字（拼音输入法会吞字） | 写文件时加 `\xef\xbb\xbf`。路径、提示词、工程名一律经 `xclip` 粘贴。 |
| **不要强杀客户端**（会弹存盘提示）；.29 上有一个最小化的终端，里面有用户的演示脚本和 key | 不要对那个终端截图；截到了就删掉。 |
| **把 docx 当提示词**：第一次抽文字时混进了 Word XML 碎片 | 用正则 `<w:t(?:\s[^>]*)?>([^<]*)</w:t>` 抽取，再做 `html.unescape`。 |
| **升级场景之前要先把 .29 上的 Docker Desktop 起来**（基线可能是 Docker 版） | r34 的升级就是这样过的。 |

## 3. 总指挥要材料时去哪取（.29，默认数据目录 `C:\ProgramData\XDisplayAI`）

- **页档**：`data\draft_archive\draft_<id>.json` / `.html`。计划轮在 `data\draft_archive\plans\project_plan_<id>_{model,screen_*}.json`；各读者角色的存档回答在 `plans\answer_*.json`。
- **后端日志**：`data\logs\app.log*`，每行时间戳后跟一个 JSON 事件，按 `session_id` / `event` 统计。`logs\services\XDisplayAI-Backend*.err.log` 内容重复，且按 10 MB 滚动。
- **客户端日志**：`workspace\client\log\ai_<pid>.log` / `app_<pid>.log`。哪个 pid 对应哪个工程，看日志开头的工程路径；页尺寸看 `[AI-CTX] page dimension`。
- **客户端模型设置**：`HKCU\Software\Tricolor\Xdisplay\ai`。`provider_key` 必须打码。
- **工程文件是加密的**：页清单只能从客户端日志和截图得到。新建工程默认有三页：页面0（800×480）、数字键盘（220×240）、全键盘（550×300）。
- 交出去之前用 `grep -rE 'sk-[A-Za-z0-9]{8,}'` 扫一遍。取证脚本的样例在 `acceptance/2026-12-16-r34-s126/materials/README.md`。

## 4. 停在哪（2026-12-17）

- r34 已交付，验收全过。5 条业务问题和第 3、4 条的材料已交总指挥（协调注 `d971e08ff`，材料 `b60b027`）。
- **第 4 条（HTML 只有 1 个变量）**：读屏角色 `screen_reader` 是**文本调用，不传图**，用 `turn_reader` 槽。百炼上这个槽默认是 `qwen3.8-max`，10 份回答全是 `texts: []`。
  - `.29` 的后端 `.env` 里没有任何模型键，只有 `LLM_PROVIDER`、`LLM_BASE_URL`、key 存放路径和补底模型路径。
  - 客户端只设了 `bailian`，`llm_author_model` 和 `llm_model_slots` 都为空。
  - 12-17 重跑结果相同，但读屏复用了存档，没有重新调用模型。
  - 「换成 `qwen3.8-max-0902` 或 openrouter 会不会读出字」还没验证。这个结论已经发给了总指挥，**还没写进协调注**。
- **下一轮**：s127 今晚可能出，以总指挥在协调注里留的行为准。后端 `audit/int-s127`，客户端 `orch/int-6001-s127`。出了就按第 1 节重跑一遍，参数 `--prev r34 --baseline r34`。
- **待清理**：builder 上的 `T:\work\014-s63f-90cb4248-r34-failed-runtime-bak`；.29 上的测试工程 `s126-t1…t5`、`s126-t5r`。
