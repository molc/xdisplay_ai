# 2026-12-09 r29 / r30：s116 + Windows 设计图还原修复；可选安装目录（含中文路径）

| 版本 | 内容 | 安装包 SHA256 | 交付目录 |
|---|---|---|---|
| r29 | 后端 `pkg/s116-win3` `61b04e275` + 客户端 `pkg/int-6001-s116-win` `28f3663a`（Xdisplay.exe `9BBA977F…`，827,924,160 字节）；安装程序“选项”页可改安装目录 | `82b2b9ec…c3745` | `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r29/` |
| **r30（当前交付）** | r29 + 安装目录含中文/非 ASCII 时 PostgreSQL 经 `C:\ProgramData\XDisplayAI-pg` 下的 ASCII 目录联接（`db1e2bb`） | `d97a4a56…3838` | `~/Downloads/XDisplayAI-0.1.4-dev-s63f-r30/` |

缺陷清单、根因与修复位置见 `docs/handoffs/2026-12-09-windows-ai-defects-and-speed.md`。

## r30 结果（.29，Win11）

| 场景 | 结果 |
|---|---|
| 先给包 | 12:05 `-r30-unverified`；交付时 `EARLY_COPY_IDENTICAL`（安装程序、MSI、cab 逐字节一致） |
| 升级：已装 r29（装在自选目录 `C:\XDAI Custom\XDisplayAI`）→ r30 | `SCENARIO2_UPGRADE_PASS`，沿用原目录 |
| 全清 / 全新安装 | `WIPE_CLEAN` / `SCENARIO1_FRESH_PASS` |
| Word 16 项 + 保存门 | `SAVED bytes=145544` |
| **中文目录安装** | 全清后用安装程序“选项”页装到 `C:\测试 目录\XDisplayAI`：成功；注册表 `InstallRoot` = 该目录；程序、数据、pgdata、客户端都在里面，`C:\ProgramData\XDisplayAI`、`C:\Program Files\XDisplayAI` 都不存在；`XDisplayAI-pg\{pgsql,pgdata}` 两个联接指向该目录；三个服务运行；`/healthz` 200；目录访问控制 `P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)` |
| **中文目录下设计图还原** | key 经剪贴板注入（`strictVision available=true`）；`仿真测试` 9 张图 → 9 页全部成页（失败 0），保存无报错。截图 `~/Downloads/windows_test-截图/r30-中文安装目录/` |

r29 装好后 5 项测试（文生页 5 页 / 仿真还原 9 页 / 素材包 7 页 / 草图 / HTML 还原 6 页）全过，截图 `~/Downloads/windows_test-截图/r29-正式包/`；r30 与 r29 只差安装脚本，后端、客户端、运行时相同。

## 未覆盖

- Windows 家庭版（.222）未实测。
- r30 在中文目录下只跑了设计图还原一项，其余 4 项沿用 r29 的结果。
