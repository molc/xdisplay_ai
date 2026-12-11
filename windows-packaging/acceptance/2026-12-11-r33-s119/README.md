# 2026-12-11 r33：s119

**交付**：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r33/`，安装包 SHA256 `597659e165360ee1bd12c048dc5f16491af9c8f85d530fd84d4aa3bb5ddde557`，与先给的 `-r33-unverified` 安装包逐字节一致（`EARLY_COPY_IDENTICAL`）。验收通过后交付目录不再带 `NOT_READY.txt`；未验收副本里的那份还在。

| 项 | 内容 |
|---|---|
| 后端 | `prod/s119` `07d3e3105`。依赖、迁移、字体相对 r32 没变。提示词表只有 `turn_reader` v1.8 → v1.9。`PAGE_HTML` 仍是 v24，`STYLESHEET` 仍是 v7。换钉用 `ops/one-click.sh backend prod/s119`，没有手改快照。没有 `NEEDS A PERSON` |
| 客户端 | `orch/int-6001-s119` `53d4c5c3`。Xdisplay.exe `0ED12C61B20469085E6E9595EB6B834B7681973D0AA4F8D7F106A9B7777C2194`，831,264,287 字节，增量编译产物 `T:\work\xdisplay-57b0b82e\bin\Xdisplay.exe`。打包前已放进 builder 的 `inputs\client\xdisplay-win64`，构建按钉校验，没有重编客户端 |
| 打包机 | 出包前 T: 从约 10.4 GiB 腾到 12 GiB 以上（删已交付的 r23/r28/r29/r30/r31 workroot）。留下 `T:\work\xdisplay-57b0b82e` 和 `T:\work\client57b0b82e-build`。打包机 Docker Desktop 保持停止 |

## .29 上先做的 windows_test

客户端是上面这份 exe，后端已是 `prod/s119`，健康检查 `strictVisionRuntime.available=true`，upstream=bailian。截图在 `~/Downloads/windows_test-截图/r33-s119/`。

| 项 | 结果 |
|---|---|
| 1 文生页 800×480，工程 s119-t1 | 5 页：成页 5、失败 0。已保存 |
| 2 仿真还原，工程 s119-t2 | 9 页：成页 9、失败 0。已保存 |
| 3 需求文档 480×800，工程 s119-t3 | 计划 7 页。第 5 页曾报「编排服务发生异常」，重做后成页。最终成页 7、失败 0，另有弹页「数字键盘」。已保存。docx 不能当素材上传（过滤器只要图片或 HTML），正文贴进提示词 |
| 4 草图，工程 s119-t4 | 1 页、52 控件，已应用到当前页并保存。结果卡有 6 处留意，页面内容与储能草图相符 |
| 5 HTML 还原，工程 s119-t5 | 19 页：成页 19、失败 0。另有弹页「数字键盘」。附件 26 个文件。已保存 |

## 整包在 .29 上的门

| 场景 | 结果 |
|---|---|
| 升级 r32 → r33 | 第一次停在基线记录：`.29` 上 Docker 引擎没开，`docker ps` 把升级脚本打成 `STOPPED_FAIL`。点开桌面上的 Docker Desktop，引擎起来（linux / docker-desktop 29.7.2）后重跑，`SCENARIO2_UPGRADE_PASS` |
| 升级后稳态 | 3.1 秒，exit 0，本机原生后端与 prompt 合同已就绪 |
| 全清 / 全新安装 | `WIPE_CLEAN` / `SCENARIO1_FRESH_PASS` |
| 全新安装后稳态 | 3.1 秒，exit 0 |
| Word 走查保存门 | `SAVE_GATE SAVED bytes=145544` |
| 发布门 | `fresh_ok True old_ok True steady_ok True`，`release-status` 为 pass |

构建阶段 `Installer correctness checks passed=134 failed=0`。单元测试 `EXIT 0`。全量构建约 43 分钟，`built_not_ready` 之后才做 .29 验收。
