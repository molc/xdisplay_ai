# 2026-12-16 r34：s126（含 LaMa 补底模型）

**交付**：`~/Downloads/XDisplayAI-0.1.4-dev-s63f-r34/`（20 个文件），安装包 SHA256 `effec92a5bd4341109ef493ba9cdff4967fadcb0d913cec39aedc2f450c3127d`，与先给的 `-r34-unverified` 逐字节一致（`EARLY_COPY_IDENTICAL`）。

| 项 | 内容 |
|---|---|
| 后端 | `prod/s126` `ac6be4777`，原样（打包线的 Windows 修复总指挥已在 s118 合进主干，UTC/en-US 那一行按总指挥意见不合）。依赖、迁移、字体相对 s117 没变；`PAGE_HTML` v24→v27，新角色 `display_pairing_reader` / `screen_reader` |
| 客户端 | `orch/int-6001-s126` `5bdb2efb` 原样（打包线 5 个客户端提交已在 s118 合入）。Xdisplay.exe `9307A9CF…`，837,323,507 字节；在 builder 的增量树上编（树当时在 s119 `53d4c5c3`，按 `d817318b..5bdb2efb` 的 90 个文件更新，核过 s119→s126 没有漏的、没有删的） |
| **补底模型** | s126（30-742）照片底上抹字的 LaMa：`runtime/native/ground-models/lama_fp32.onnx`（Carve/LaMa-ONNX，Apache-2.0，208,044,816 字节，sha `1faef530…`，从 .21 `data/models` 取）。安装时写 `XDISPLAY_AI_STRICT_GROUND_MODEL_PATH`；出包检查 `Assert-NativeGroundModel` 按后端源码里的 `WEIGHTS_SHA256` 核，没有或不符就不出包（没有它后端静默退回旧填法）。运行时树 `717c68c5…`，10,010 个文件，1,060,220,304 字节。onnxruntime 1.23.2 运行时里本来就有 |

## .29

| 场景 | 结果 |
|---|---|
| 出包前：热更新 s126 后端 + 换 s126 客户端 + 放 LaMa | 设计图还原 9/9 成页；LaMa 用随包 Python 加载 5 s、512×512 一次推理 2 s |
| 升级 r33 → r34 | `SCENARIO2_UPGRADE_PASS`（先开了 .29 的 Docker Desktop 引擎，r33 时它没开会让升级停在基线记录） |
| 全清 / 全新安装 | `WIPE_CLEAN` / `SCENARIO1_FRESH_PASS`；装好后 LaMa 在位、环境变量已写、后端 `ac6be4777`、客户端 `9307A9CF` |
| Word 16 项 + 保存门 | `SAVED bytes=145544` |
| key 在客户端保存（全新安装、后端无 key） | 保存后两条提示消失（d817318b 在 s126 里仍然有效） |

## windows_test（装好的 r34，截图 `~/Downloads/windows_test-截图/r34-s126/`）

用户 12-16 提供的测试 key 在当天约 11:5x 起被百炼判 `401 invalid_api_key`（直连 dashscope 核实），换用户新给的 key 后重跑（只经剪贴板，不落文件）。

| 项 | 结果 |
|---|---|
| 1 文生页 800×480（s126-t1） | 5/5 成页，未连的键 0 |
| 2 仿真还原（s126-t2） | 9/9 成页，未连的键 0；生成中切到别的页（c-550）不影响 |
| 3 需求文档 480×800（s126-t3b） | 7/7 成页，未连的键 0（正文从 docx 取，2,034 字） |
| 4 草图（s126-t4） | 51 控件，已应用、已保存 |
| 5 HTML 还原（s126-t5） | 计划 22 页（弹出页 16 张）；22/22 成页，未连的键 0 |

## s126 可测项（只列，不改）

能看到在 Windows 上成的：c-550（生成中切页）、c-552（配置区滚动、保存键固定在底）、c-553（AI 面板全文总览可选可拷）、31-102（HTML 计划阶段边读边讲进度）、30-730（还原页页名 = 设计图文件名，如 `01_首页`）、30-694（自由页子页都有「返回」）、保存 key 后两条提示消失。

发现的问题（业务侧，交总指挥 / 用户亲测时核）：
1. 变量名机械截短、连续下划线：`corridor_lig__switch`、`dining_room___switch`、`completed_nu_g_count`、`sketch_charg_dicator` 等（s126 已知项）。
2. 需求文档工程的变量表里有十几个常量变量 `CONST_I16_10 / _20 / … / _85`。
3. 草图页自动加的「返回」键压在内容面板上；页面整体偏灰（可能是已知的 30-751）。
4. HTML 还原 22 页，整个工程只有一个用户变量 `数值1`；「风扇转速 2680 RPM」「设备 IP」这类读数没看到绑变量（s126 说读数 / 值类控件都带变量，需核）。
5. key 失效（上游 401）时面板说「这句话没能读懂（理解意图的模型没有给出可用的回答）」，应说 key 无效 / 未授权。
