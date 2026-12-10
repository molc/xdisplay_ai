# 2026-12-10 r32：s117 + Windows 修复 + 保存 key 后重取 health

**交付**：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r32/`，安装包 SHA256 `060d56b954dc44d6c99206092f714200eeb10a503452376c481ee78a1eefde13`，与 07:02 先给的 `-r32-unverified` 逐字节一致（`EARLY_COPY_IDENTICAL`）。

| 项 | 内容 |
|---|---|
| 后端 | `pkg/s117-win1` `21cbb4787` = prod/s117 `0b0a2243f` + `fix/windows-os-open-binary` 5 个提交（cherry-pick 无冲突）；依赖 / 迁移 / 字体与 s116 相同，原生运行时套件原样复用 |
| 客户端 | `pkg/int-6001-s117-win` `d817318b` = orch/int-6001-s117 `9859001c` + Windows 修复 4 个 + `d817318b`（保存 provider key 后重取 `/assistant/health`）；Xdisplay.exe `6F6492C1…`，828,939,818 字节；增量编译（只改 30 个文件，12 分钟；再改 1 个文件 9 分钟） |
| r31 | s117 不含 `d817318b`（`ed08eab0…`），没有完成验收，作废 |

## 用户报的问题（12-10，Windows r29）

「服务端版本旧，不能自动识别附件」+「设计图/整工程通道当前不可用：strict_vision_model_pin_mismatch」，生成一页后再给多页提示词点开始被拒，新建工程就好。
根因：客户端只在启动 / 每次严格请求前 / 加附件时取 `/assistant/health`，保存 key 后不取；启动时后端没有 key（provider 缺省 openrouter，先比模型 ⇒ `pin_mismatch`，不带 capabilities），之后一直用这份旧答案。升级或全新安装后客户端本地（HKCU）还记着 key、后端没有，就是这个状态。
.29 上修复前、修复后各复现一次；装好的 r32 上全新安装自然出现同一状态，在客户端保存 key 后两条提示立即消失。

## .29 结果

| 场景 | 结果 |
|---|---|
| 升级：r30 → r32 | `SCENARIO2_UPGRADE_PASS` |
| 全清 / 全新安装 | `WIPE_CLEAN` / `SCENARIO1_FRESH_PASS` |
| Word 16 项 + 保存门 | `SAVED bytes=145544` |
| key 在客户端保存（全新安装、后端无 key） | 保存后两条提示消失、「+ 添加」可用 |
| windows_test 1 文生页 | 5/5 成页 |
| windows_test 2 仿真还原 | 9/9 成页，已保存 |
| windows_test 3 需求文档 480×800 | 7/7 成页 |
| windows_test 4 草图 | 成页（50 控件），已应用已保存 |
| windows_test 5 HTML 还原 | 6/6 成页 |

截图：`~/Downloads/windows_test-截图/r32-s117/`；修复前后对照：`~/Downloads/windows_test-截图/s117-服务端版本旧-修复验证/`。

## 顺带

- 用户报的页名乱码（「棣栭〉」）：`windows_test.zip` 用 Windows 自带「全部解压缩」解开，Mac 打的 zip 没标 UTF-8，文件名在磁盘上就已经是乱码，不是软件问题。
- 邮件提测项由用户自测；顺手跑过的两条留作参考：按键步进（TEMP_SET 加 1 最大 30）成；「把这个数字显示改成进度条」回复说已换成进度条，但图层里仍是数字文本（截图在 `邮件测试-仅供参考/`）。
- one-click：`--prev` 的包里有与本次相同的 `NOT_READY.txt` 时，上传阶段先删、增量上传又跳过，包里就少了它（r32 early 失败一次）；已改为不删。
