# r34 第 3、4 条的材料（总指挥 12-17 要的）

取自 .29（r34 = 后端 `ac6be4777`，客户端 `5bdb2efb`），数据目录 `C:\ProgramData\XDisplayAI`。日志里的事件只留 JSON 事件行，去掉了 `ws.*` 和 `http.*`。已扫过，没有任何 key。

## 第 3 条：草图页的「返回」键（`item3-sketch/`）

- `draft_6139a2ad823c.json` / `.html`：那一轮的页档。
- `backend-events-21.50-21.57.jsonl`：会话 `chat_session_5b756aa6…` 的后端事件。
- **发送前工程里的页**：客户端菜单「新建工程」，800×480，工程名 `s126-t4`。依据是客户端日志 `ai_4872.log` 21:50:13 的三行页尺寸和应用后的截图。

  | ID | 页名 | 尺寸 | 说明 |
  |---|---|---|---|
  | 0 | 页面0 | 800×480 | 空白，当前页 |
  | 1 | 数字键盘 | 220×240 | 键盘页 |
  | 2 | 全键盘 | 550×300 | 键盘页 |

  所以新建工程不是「只有两张键盘页」，而是一张空白「页面0」加两张键盘页。用户 12-17 在 .29 上新建的工程「341」也是这三页。
- **页档里看到的经过**：
  1. 面板提示「按『新建一页』处理：当前没有打开的页，也没有选中的件」；告示是 `sketch.lane.new_page`。
  2. 出口规矩给作者的提示（`authoring_session.messages[3]`）里有「The keys listed below lead off this page to other pages of the project … `返回 → 页面0`」。
  3. 作者照画：`data-role="nav-back"`，位置 (406, 66)，120×48。
  4. 结果 `componentPlan[50]` 是 funcbutton「返回」，`function_page_id = page:1bad996327d9`；草图自己的「首页」键（`componentPlan[1]`）也连到同一页（告示「『首页』→『页面0』（首页）」）。
  5. 稿最后应用到 ID 0 这一页上：客户端日志 `[AI-STAMP] page=1 … reason=apply_blank_page_write`，`projectPageCount=3`，页随后改名「参考草图」。
- **结论**：程序加的「返回」指向的「页面0」就是这张稿要替换的那一页，所以「返回」和「首页」都连回本页。键的位置 (406, 66) 正好压在中间那列面板的上沿，就是截图里看到的压住内容。

## 第 4 条：HTML 只有一个变量（`item4-html/`）

- **轮次**：会话 `chat_session_a87bbb13-6918-4a9f-99ce-4dff5842c818`。
  - 计划轮 21:57:37 – 22:02:33，`project_plan_ready`，用时 296.5 s。
  - 出页 22:03:49 – 22:05:25，共 22 页。
- **型号**：
  - 客户端设置 `HKCU\Software\Tricolor\Xdisplay\ai`：`llm_upstream_provider = bailian`，`llm_author_model` 为空，`llm_model_slots = {}`，即全部用后端缺省。
  - 实际调用（`agent.llm.provider_fingerprint.served_model`）：
    - HTML 这一轮 19 次全是 `qwen3.8-max`：`screen_reader` v1.0 18 次，`behavior_reader` v1.0 1 次。
    - 识图通道 `strictVisionRuntime.upstream = bailian`；这一轮没有调用 `qwen3-vl-plus`，草图那一轮用了 1 次。
- **事件条数**（HTML 会话，21:57:30 – 22:06）：

  | 事件 | 条数 |
  |---|---|
  | `read_display_declaration.merged` | **0** |
  | `write_action_declaration.merged` | 1 |
  | `write_action_declaration.variable_ref_never_claimed` | 5 |
  | `agent.llm.provider_fingerprint` | 19 |
  | 名字带 `failed` / `unavailable` / `timed_out` 的事件 | **0** |

  - 计划轮的 `sessions_timed_out` 为 0，`sessions_replaced` 为 2。
  - `html_read` 跑了 4 段，用时 90 s / 38 s / 157 s / 7 s。结果：`found 22`、`popups 16`、`jumps 93`、`writes 13`、`behaviours 106`、`screens 22`。
- **计划轮的页档**（`plan/`）：
  - `project_plan_e654a463…_model.json`：22 页。
  - 22 份 `…_screen_*.json`：只有 1 屏 `reads` 有 6 条，其余 21 屏 `reads` 都是 0。
  - 10 份 `answer_*.json`：`screen_reader` 的存档回答。10 份全是 `"texts": []`，只有 3 份带了 `groups`（两组 options、一个 keypad）。也就是说，读屏角色没有把任何一段字判成值或设定。
- **出页的页档**（`page-drafts/`，22 份）：
  - 控件只有 funcbutton 152、image 24、status_graphictext 5 三类。没有一个 numerictext、wordtext、statictext：所有字，包括「2680 RPM」、IP 地址这类读数，都留在底图里，所以没有变量。
  - 告示：`unbound_interactive_carrier.disclosed` 54 条，`structural_behaviour_need.unresolved` 9 条，`html_sliders_left_in_page` 1 条。
- **与 staging 的差别**：staging 上是 13 页、17 个值类控件都有变量。这边 16 个同形弹层没有合并，`popups 16`，页数 22。
- **重跑**：还没做。.29 上客户端弹出「你已在其他设备上登录」（用户的账号会话），我没有替用户处理，等用户回话再跑。
