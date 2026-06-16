# AI 识图生成标题系统

本仓库是一个本机 macOS 拖拽工具：把同格式 `.xlsx` 商品表拖入应用，读取 `淘宝类目`、`宝贝旧标题`、`颜色值` 和商品图，调用 OpenAI Chat Completions 兼容接口生成标题，并写回 Excel 的 `宝贝新标题` 列。

## 功能

- 拖拽或选择 `.xlsx` 文件。
- 解析 WPS `DISPIMG` 图片链路，把商品图作为 vision 输入。
- 默认不覆盖已有 `宝贝新标题`，可在界面开启覆盖。
- 支持并发 `1 / 3 / 5`，默认 `3`。
- 显示总进度和行级状态。
- 保存最近 50 次本机历史记录。
- 支持额外标题要求、禁用词和每行修正重试次数。

## API 配置

worker 当前使用：

- Host：`https://grsaiapi.com`
- Endpoint：`/v1/chat/completions`
- Model：`gemini-3-pro`
- Key 环境变量：`GRSAI_API_KEY`

设置 key：

```bash
launchctl setenv GRSAI_API_KEY '替换为后台新 key'
```

设置后完全退出并重新打开 app。

不要把真实 API key 写进源码、测试、日志、文档、表格或 git。

## 标题规则

- 最终写入标题必须正好 30 个字。
- `宝贝ID` 不参与标题生成，也不能进入 prompt。
- 有 `宝贝旧标题` 时，旧标题内容不能删减；允许重排，但每个字出现次数不能少于旧标题。
- 旧标题不足 30 字时，最多只能补剩余字数，补充优先级为 `领型 > 颜色 > 形容词`。
- 旧标题正好 30 字时不新增补充词。
- 旧标题超过 30 字时因为不可删减，该行失败且不写入。

## 构建

```bash
swift test --filter TmallTitleGeneratorCoreTests
script/build_tmall_title_generator.sh --build-only
```

安装到桌面：

```bash
script/install_tmall_title_generator_to_desktop.sh
```

更多接手说明见 [docs/TmallTitleGenerator.md](docs/TmallTitleGenerator.md)。
