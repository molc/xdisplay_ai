# r49 · S144 Windows 验收（2026-12-29，.29）

后端 `d9b154346`（与生产 `prod/s144-shipped` = `432260e6e` 运行代码相同），客户端 `client/s144` 3c576707，安装包 bundle `fd398513…`。
截图与后端日志在打包机 `~/Downloads/windows_test-截图/r49-S144-Windows验收/`。问题逐条见 `../open-issues.md`「S144 Windows 验收发现」。

- 安装：从 r48 升级 21 / 21（起步时三个开关写成 false），全新装 19 / 19，保存门过，封装 pass。
- `materials/html-roaster/index.html`：打包线自写的两屏 HTML（W13 的复现材料）。提示词「基于html还原工程页面」，工程 800×480。
