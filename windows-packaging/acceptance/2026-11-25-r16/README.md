# 2026-11-25 r16 验收与交付记录（s70 后端 + 客户端 3fd158a8）

**放行版本：r16**，包装源码 `d15d74c1`（builder 构建提交；之后的提交只改 `ops/`），安装包 `XDisplayAI-0.1.4-dev.exe`
SHA256 `745c0c538226034c9637b35d26bc664e83c55506a878753d42761211ddfb65b2`，交付目录
`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r16/`（24 个文件，2.5 GB，`release-status.json` = `pass`，本机 verify-dist 23/23 一致）。
Word 走查截图在 `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r16-word/`，副本见本目录 `evidence/word/`。

## 1. 为什么 r15 不能交付，r16 改了什么

| | r15（2026-11-24） | r16（本次） |
|---|---|---|
| 后端 | prod/s70 `61d37700a`，镜像 `b4de0e17…` | 同 r15，未动 |
| 客户端 | `579d3509` + 草图预览地址修正，Xdisplay.exe `01C1CA0E` | **`3fd158a8` = 上述 + Windows 工程保存修复**，Xdisplay.exe `42A26297`（783,930,134 B） |
| Word 16 项 | 全部通过 | 全部通过（见 §3） |
| 保存工程 | **每次都报「项目文件保存失败」，工程 json 从未落盘** | 保存门通过：`161.json` 145,544 B 落盘，无报错 |

r15 的缺陷：严格线 c126「原子保存」（`8a372d01`）先用 `QTemporaryFile` 占住 `<工程>.json.staging.XXXXXX`，只 `close()` 不释放，
再让 `QSaveFile::commit` 去替换它；Windows 不允许替换仍被占用的隐藏临时文件，日志为
「文件写入/提交失败 … 期望 145542 字节，实际 145542 字节」。这与 c-183 修过的图库临时文件问题同类。
修法（xdisplay 分支 `fix/windows-project-save-staging`，提交 `3fd158a8`）：占名后关闭并删除 holder，再写普通文件，
由 `StagingFile` 守卫清理暂存；`tests/integration/c126_atomic_project_save_v1` 在 Mac 上 12/12 通过。**该分支尚未并入 `orch/int-6001-s67`，也未推送。**

## 2. .29 两场景 + 二次启动（`ops/one-click.sh package r16 --prev r15 --baseline s63f`）

| 场景 | 结果 | 要点 |
|---|---|---|
| 场景二：已装 **2026-11-11 交付的 r12（0.1.4 s63f）** → 升级 r16 | `SCENARIO2_UPGRADE_PASS`，**19/19 门** | 卸当前 20 s；装 r12 基线 252 s；升级 r16 194 s，exit 0，不要求重启；app 镜像 `f65e76a3…`→`b4de0e17…`；seed/workspace 的 Xdisplay.exe 均为 `42A26297`；pg 卷、工程、哨兵配置保留 |
| 二次启动（升级后） | 3.1 s，exit 0 | 「本机后端已就绪，且为本包 s63f 镜像与 prompt 合同，无需重复初始化」 |
| 全清 | `WIPE_CLEAN` | |
| 场景一：全新安装 | `SCENARIO1_FRESH_PASS`，**17/17 门**，206.8 s，exit 0 | 健康即通过，四容器本地 Linux 引擎 |
| 二次启动（全新后） | 3.1 s，exit 0 | |

证据：`evidence/r16/{upgrade,fresh}-r16-state.json`、`steady-r16-after-*.json`、`windows-pass-dot29.json`（三项 pass）、`release-status.json`。
本次没有做 0.1.3 → r16 的升级（r15 已做过且安装器未变）；下次交付前若安装器脚本有改动，再跑一次 `--baseline 013`。

## 3. 莫工 Word 16 项（`~/Downloads/莫工AI体验.docx`）在 r16 客户端上

| # | 项 | 结论 | 证据 |
|---|---|---|---|
| 1 | 分辨率下拉 | 通过，列出 320*240…800*480 等 | `03-item1-resolution-dropdown.png` |
| 2 | 窗口按钮 | 通过，最小化/最大化/关闭可用 | `04-…canvas.png`、`16-item2-minimized.png` |
| 3 | XD 图标 | 通过（r15 走查已核，客户端资源未变） | r15 截图 |
| 4 | 键盘页 300/301 | 通过，`数字键盘`/`全键盘` 页签 | `04-…canvas.png` |
| 5 | 首个工程画布 | 通过，800×480 白底画布 | 同上 |
| 6 | 界面清晰度 | 通过（主观） | 同上 |
| 7 | 工程属性分辨率 | 通过（r15 走查已核） | r15 截图 |
| 8 | 图片库/系统图库 | 通过，系统图库有 15+ 张内置图 | `07-item8-system-gallery.png` |
| 9 | 字体库 | 通过（r15 走查已核） | r15 截图 |
| 10 | 指令工具 | 通过（r15 走查已核） | r15 截图 |
| 11 | 转换工具 | 通过（r15 走查已核） | r15 截图 |
| 12 | Lua 编辑器 | 通过，ZeroBrane 打开工程 `private/main.lua` | `08-item12-lua-editor.png` |
| 13 | 帮助文档 | 通过，打开 179 页《Xdisplay 使用手册 V2.4.4》 | `11-item13-help-pdf.png` |
| 14 | 关于/二维码 | 通过，V2.4.4 + 公众号二维码 | `10-item14-about-qr.png` |
| 15 | AI 工作区 | 通过，引导文案 + 示例提示 + 「最近可达」 | `12-item15-ai-workspace.png` |
| 16 | 配置/总览提示 | 通过，悬停显示「配置」「总览」 | `13-…config.png`、`14-…overview.png` |
| 保存门 | Ctrl+S 后工程 json 落盘 | **通过**（r15 在此失败） | `15-after-save.png`、`save-gate.txt` |

项 3/7/9/10/11 在 r15 客户端上用同一套资源/代码路径核过，r16 只改了 `tc_project.cpp` 的保存路径，故沿用；下次客户端大改时 `word-walk.sh` 要补这几项的坐标。

## 4. 一键打包落地情况与本次踩的坑（都已修进 `ops/`）

入口见 `ops/README.md §0a`。本次 r16 是第一次全程用 `ops/one-click.sh` 跑通，中途修了 9 个脚本问题，之后再跑不会再遇到：
qga 尾行吞掉 DONE 判定；NOT_READY.txt 在放行前本就不一致；远端后台进程把 ssh 挂住（改 `setsid -f` + `ssh -n`）；旧 run 残留的
接收端占用端口把上传吞进 r6 目录（改为每次自起接收端 + 自选空闲端口）；上传进度文件的旧 DONE；渲染用的是宿主机过期钉表
（sync 时一并同步 `manifests/pins`）；拼音输入法吃掉 Win+R 命令（run29p/launch-elev 改剪贴板粘贴，xclip 输出要重定向）；
客户端源码包含 Windows 建不了的文件名（`pack-client.sh` 只打 src/data/res/bin/images）；Xdisplay.exe 自带 requireAdministrator，
直接拉起会弹 UAC（walk 自动点「是」）。

## 5. 遗留

- xdisplay 分支 `fix/windows-project-save-staging`（3fd158a8）要并入 `orch/int-6001-s67` 并推送；c126 测试在 Windows 上是 SKIP 的，建议补一个 Windows 可跑的保存用例作为客户端构建门。
- `/dev/shm/xdai-pkg-r6` 被本次误传的 r16 文件覆盖了几份（历史目录，不影响交付）。
- 「不走两场景也能出可靠包」的分层方案见会话结论：只改后端 → 构建门 + builder 内起栈健康检查；只改客户端 → Windows 客户端自检作为构建门；改安装器 → 仍走两场景（可换成 VM 快照）。需要你拍板放行规则。
