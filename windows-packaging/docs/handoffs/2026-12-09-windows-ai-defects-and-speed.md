# 2026-12-09 复盘：Windows 本地版 AI 功能缺陷与出包为什么慢

写给下一次出包的人（含下一个打包 agent）。先读第 3 节的规则再动手。

## 1. 这一天发现的问题（最终全部修好，r29 交付）

用户的测试清单在 `~/Downloads/windows_test/readme.md`（5 项：文生页、仿真还原、素材包 480×800、草图、HTML 还原）。前几轮验收只测了安装、升级、Word 走查和单页生成，没测这 5 项；设计图还原（严格还原）这条链路在 Windows 上从没跑过，问题全在它上面。

### 1.1 一个一个撞出来的（上午到傍晚）

| # | 现象 | 根因 | 修在哪 |
|---|---|---|---|
| 1 | 上传设计图"取不到图片"（`chat_upload.not_found`） | `os.open` 没带 `O_BINARY`，文本模式读 PNG 到 `0x1A` 就停（只读 5 字节） | 后端 `318a986b2` |
| 2 | 计划超时，页标题读不出 | 打包的 OCR 模型漏了拉丁文识别清单的 2 个文件 | 打包：运行时补齐，出包检查 `Assert-NativeOcrModels` |
| 3 | `pre_d_archive_unavailable` | 草稿存档对**目录** `fsync`（Windows 不能打开目录） | 后端 `aa5fde531` |
| 4 | `core_witness_font_face_mismatch` | 字体一致性检查要求族名字面、`name` 表相同；Windows 对可变/注册字体给的不同 | 客户端 `1fc6c400`（已进 s116） |
| 5 | `core_witness_clone_cleanup_failed` | 读完克隆里的 `project.json` 没关就删目录 | 客户端 `1bbfd0e7` + 重试 `ce9ceae0` |
| 6 | `strict_mixed_preflight_failed`（后端 `[Errno 9] Bad file descriptor`） | 对**只读**文件描述符 `fsync`（Windows 要写权限） | 后端 `5cca833e9` |
| 7 | `strict_mixed_journal_begin_failed` | 客户端事务日志 `syncDirectory` 用 `::open(目录)` | 客户端 `57b0b82e` |

### 1.2 一次性排查找出来的（并行审计后端 + 客户端，一次改完）

客户端 `28f3663a`：重开核验目录只删一次（同 #5）；828 MB 的 exe 每个子进程要算好几遍 SHA256（每次 10–15 秒，吃掉 60 秒预算）→ 每进程只算一次；回滚时重写已被 Windows 锁住的工程字体 → 内容相同不重写；事务日志 `.prev` 删/改名被杀毒占用 → 重试；工程清单遇 `Thumbs.db`/`desktop.ini`/`.lnk` 误报；子进程没有 `TEMP`；缩略图 `file://C:/` 写错；临时目录根为空时会在安装目录里写和删（兜底）。

后端 `61b04e275`：作者 HTML 文本模式写盘变 `\r\n`，重试丢失指导；HTML 包浏览器随系统时区/语言（固定 UTC/en-US，同 Linux 容器）；临时目录清理偶发占用让成功的生成判失败；发布图片时覆盖被占用的文件；HTML 包里 Windows 不允许的文件名直接报错；带冒号的草稿编号；十多处文本读写没写 `encoding="utf-8"`（中文 Windows 默认 GBK）；看门狗异常类型。

记录不改（很少碰到）：超长路径（>260）、只读属性、路径大小写、OCR 内存上限在 Windows 不生效、日志轮转、MIME 取自注册表、key 文件权限（安装包后续加访问控制）。

| 版本 | 后端 | 客户端 |
|---|---|---|
| r29（交付） | `pkg/s116-win3` `61b04e275` = prod/s116 + 上面全部后端修复 | `pkg/int-6001-s116-win` `28f3663a` = orch/int-6001-s116 + 上面全部客户端修复 |
| 给总指挥合主干（协调注 12-09 11:3xZ 已留） | 分支 `fix/windows-os-open-binary`（尖 `707971cf1`） | 分支 `pkg/int-6001-s116-win` 上 `8ff82642..28f3663a` 这 4 个提交 |

## 1.3 给开发的 Windows 雷区清单（Mac/Linux 开发、Windows 运行，这个现状不变）

写代码时避开，审查时专门找：

| 类别 | 错误写法（Mac/Linux 上没事） | 正确写法 | 在 Mac/Linux 上怎么测出来 |
|---|---|---|---|
| 二进制读写 | `os.open(path, O_RDONLY)`；C++ `fopen(p,"r")`；`QIODevice::Text` 读要算哈希的字节 | 加 `getattr(os,"O_BINARY",0)`；`"rb"`；不用 Text | 测试里 monkeypatch `os.O_BINARY` 为非零，断言 `os.open` 收到了它 |
| 文本编码 | `open(p)` / `read_text()` / `write_text(s)` 不写编码 | 一律 `encoding="utf-8"`；要比较字节的用 `write_bytes` | `PYTHONUTF8=0 LC_ALL=zh_CN.GBK` 跑一遍相关测试 |
| 目录 fsync | `os.open(dir)`+`fsync`；C++ `::open(dir,O_RDONLY)` | Windows 上跳过（NTFS 日志保证改名持久） | monkeypatch `os.open` 对目录抛 `PermissionError` |
| 只读 fsync | 只读打开后 `fsync` | 只对写打开的描述符 fsync | monkeypatch `os.fsync` 对只读 fd 抛 `EBADF` |
| 删除/覆盖打开的文件 | 文件句柄还开着就 `remove`/`removeRecursively`/`os.replace`；子进程刚退出就删它的工作目录 | 先 `close()`；删除/改名在 Windows 上短暂重试；内容相同就不覆盖 | 代码审查：同一作用域里"打开"在"删除"之前且没 close |
| 改名覆盖 | 依赖 POSIX `rename` 原子覆盖 | 先删目标或 `os.replace` + 重试 | — |
| 文件名 | 冒号、`* ? " < > |`、结尾点/空格、`CON`/`NUL` | 入库前转义或拒绝 | 单测构造这些名字 |
| 进程/环境 | `HOME`/`TMPDIR`/`XDG_*`、`SIGTERM`、`/proc`、`resource`、`/tmp` | Windows 用 `TEMP`/`TMP`、`TerminateProcess`；`/proc` 等加 Windows 分支 | — |
| 大文件反复哈希 | 每次启动都对 800 MB 的 exe 算 SHA256 | 每进程缓存 | — |
| 字体 | 比较族名字面或 `name` 表 | 比较字形/度量表 | — |
| 本机环境 | 浏览器跟随系统时区/语言 | 显式 `timezone_id`/`locale` | — |

## 1.4 出包前必过的 Windows 功能验收

在 .29 上（后端热更新 + 客户端换 exe 即可，不必出整包）把 `~/Downloads/windows_test/readme.md` 的 5 项跑完，**设计图还原必须 9 页全部成页并能保存**，截图放 `~/Downloads/windows_test-截图/<项>/`。5 项都过了才出整包；整包装好后再跑一遍。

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

## 4b. 安装目录与 Windows 版本

- **用户可选安装目录**（r29 起）：安装程序“选项”页改目录，程序和数据都放进去（`<目录>\data`）；默认仍是 Program Files + ProgramData。升级沿用原目录（注册表 `InstallRoot`）。新数据目录复制 ProgramData 的访问控制（SYSTEM/管理员全权，普通用户只读）。
- **中文/空格目录**：PostgreSQL 的 initdb 不认非 ASCII 路径（报 `invalid byte sequence for encoding UTF8`，安装 0x80070643）；8.3 短名在中文系统上仍是中文，不能用。做法：目录含非 ASCII 时在 `C:\ProgramData\XDisplayAI-pg` 建 ASCII 目录联接（`pgsql`、`pgdata`）指过去，服务走联接；卸载和 `Wipe-29.ps1` 一并删。提交 `db1e2bb`，r30 起。
- **Windows 版本**：Windows 10/11 64 位，家庭版、专业版、企业版都行（不用 Docker/WSL/Hyper-V）；要管理员权限安装；内存 8 GB 起、16 GB 宽裕；磁盘约 3–4 GB；端口 18001、55432、8090 不能被占。实测只在 .29（Win11）上，家庭版待 .222 补测。
- **后端进程**已设 `PYTHONUTF8=1`、`PYTHONIOENCODING=utf-8`。

## 5. 还要做的

- 客户端：`src/scripts/update/Update-XDisplayClient.ps1` 会强制关掉客户端，改成先提示保存；“替换客户端”脚本做进安装包。
- 安装包里不变的原生运行时单独成 cab 并缓存，出包再省 10–15 分钟。
- c126 门复用正式编译的中间文件，约省 15 分钟。
- 第二台 Windows 测试机（.222 或克隆 .29），安装/升级验收和 AI 测试分开跑。
- 打包机加 CPU/内存（需用户调整虚拟机）。
