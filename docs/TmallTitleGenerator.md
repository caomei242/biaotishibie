# 天猫标题生成

`TmallTitleGenerator` 是一个本机 macOS 拖拽小工具：把同格式 `.xlsx` 表格拖进去，按每行商品信息和商品图生成天猫标题，并把结果写回 `宝贝新标题` 列，输出一个新 Excel 文件。

## 入口和文件

- 桌面 app：`/Users/gd/Desktop/天猫标题生成.app`
- Swift UI：`Sources/TmallTitleGenerator/`
- Swift Core：`Sources/TmallTitleGeneratorCore/`
- Python worker：`worker/tmall_title_worker.py`
- worker 单测：`Tests/TmallTitleGeneratorWorkerTests/`
- Swift Core 单测：`Tests/TmallTitleGeneratorCoreTests/`
- 构建脚本：`script/build_tmall_title_generator.sh`
- 安装脚本：`script/install_tmall_title_generator_to_desktop.sh`
- 图标源：`Resources/TmallTitleGeneratorIcon.png`

## Excel 格式

表头按当前样例固定识别：

- `宝贝ID`
- `淘宝类目`
- `宝贝旧标题`
- `宝贝缩略图`
- `颜色值`
- `宝贝新标题`

`宝贝ID` 只用于原表保留，不参与标题生成，也不能进入 prompt。

WPS 图片使用 `DISPIMG` 链路：

- 单元格公式类似 `_xlfn.DISPIMG("ID_...",1)`
- 图片映射：`xl/cellimages.xml`
- 图片关系：`xl/_rels/cellimages.xml.rels`
- 图片资源：`xl/media/*.webp`

worker 会解包 `.xlsx`，解析图片 ID 到实际图片文件，再把图片作为 `image_url` 的 data URL 发给兼容接口。

## API 配置

当前 API 配置在 `worker/tmall_title_worker.py` 顶部：

```python
API_HOST = "https://grsaiapi.com"
CHAT_COMPLETIONS_ENDPOINT = f"{API_HOST}/v1/chat/completions"
MODEL = "gemini-3-pro"
API_KEY_ENV = "GRSAI_API_KEY"
```

接口必须兼容 OpenAI Chat Completions：

```bash
curl https://grsaiapi.com/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer YOUR_API_KEY' \
  -d '{
    "model": "gemini-3-pro",
    "messages": [{"role": "user", "content": "Say this is a test!"}],
    "temperature": 0.2,
    "stream": false
  }'
```

Key 只从环境变量 `GRSAI_API_KEY` 读取：

```bash
launchctl setenv GRSAI_API_KEY '替换为后台新 key'
```

设置后完全退出并重新打开 app。真实 key 不得写进源码、测试、日志、状态卡、文档或输出表格。用户在聊天里发过的 key 都视为已暴露，正式使用前应去后台轮换。

## 标题规则

- 只接受正好 30 个字。
- 不允许 29 字，不允许 31 字。
- 有 `宝贝旧标题` 时，旧标题内容不能删减：最终标题必须完整保留旧标题的全部字，且每个字出现次数不能少于旧标题。
- 允许重排旧标题内容，但不能删字、少字或把旧标题内容替换成同义词。
- 旧标题不足 30 字时，最多只能新增剩余字数的补充词；补充优先级是 `领型 > 颜色 > 形容词`。
- 旧标题正好 30 字时，不新增补充词。
- 旧标题超过 30 字时，因为规则要求不可删减，worker 会让该行失败且不写入。
- 不使用 `宝贝ID`。
- 输入只结合 `淘宝类目`、`宝贝旧标题`、`颜色值`、商品图片。
- 不编造品牌、材质、授权、价格、功效等无法从表格或图片确认的信息。
- 只写入最终 1 条标题，不新增候选列。
- 默认禁用词：`针织`、`毛衣`、`羊毛`、`真丝`、`纯棉`、`棉麻`、`皮革`。

模型返回不合格标题时，worker 会使用文本-only 修正请求重试。默认每行最多修正 `1` 次，可在配置页改为 `0 / 1 / 2 / 3`。最终仍不合格时，该行失败且不写入 `宝贝新标题`。

本地硬校验会检查生成标题是否完整保留旧标题的所有字符和数量。默认禁用词只拦截新生成出来的禁用词；如果禁用词本来就在旧标题里，保留旧标题不会因此失败。

## UI 功能

- 拖拽 `.xlsx` 或点击 `选择文件`。
- `覆盖已有标题` 默认关闭；关闭时已有 `宝贝新标题` 的行会跳过。
- 并发选择：`1 / 3 / 5`，默认 `3`。
- 配置页：
  - 额外标题要求
  - 禁用词列表
  - 每行最多修正次数
- 行级进度：
  - 总行数
  - 已写入
  - 已跳过
  - 失败
  - 每行状态、标题长度和耗时
- 历史记录最多保留 50 次。
- `重试空白行` 会拿当前输出文件或历史输出文件再跑一次，并强制不覆盖已有标题，因此只会重跑 `宝贝新标题` 为空的行。

## 本地存储

配置和历史保存在：

```text
~/Library/Application Support/TmallTitleGenerator/settings.json
~/Library/Application Support/TmallTitleGenerator/history.json
```

这些文件只能保存规则、禁用词、修正次数、输入/输出路径、耗时和行数摘要；不能保存 API key、完整 prompt payload 或图片 base64。

## 输出文件

输出文件放在输入 Excel 同目录，命名为：

```text
原文件名_已生成标题_YYYYMMDD-HHmmss.xlsx
```

如果同一秒已有同名文件，会自动追加序号，避免覆盖原文件。

## 构建和安装

```bash
cd "/Users/gd/Desktop/主业--ai识图生成标题系统"
script/build_tmall_title_generator.sh --build-only
script/install_tmall_title_generator_to_desktop.sh
```

安装后确认 worker 已同步：

```bash
diff -q worker/tmall_title_worker.py "dist/天猫标题生成.app/Contents/Resources/tmall_title_worker.py"
diff -q worker/tmall_title_worker.py "/Users/gd/Desktop/天猫标题生成.app/Contents/Resources/tmall_title_worker.py"
```

## 测试

```bash
python3 -m unittest Tests/TmallTitleGeneratorWorkerTests/test_tmall_title_worker.py
swift test --filter TmallTitleGeneratorCoreTests
swift test
script/build_tmall_title_generator.sh --build-only
script/install_tmall_title_generator_to_desktop.sh
```

安全扫描示例：

```bash
rg -n 'sk-[A-Za-z0-9]|Bearer [A-Za-z0-9_-]{16,}' \
  worker Sources/TmallTitleGenerator Sources/TmallTitleGeneratorCore \
  Tests/TmallTitleGeneratorWorkerTests Tests/TmallTitleGeneratorCoreTests \
  script/build_tmall_title_generator.sh script/install_tmall_title_generator_to_desktop.sh
```

真实接口冒烟可以先做单行临时样例，避免一次消耗 14 行调用。

## 故障排查

- App 提示缺少 key：确认执行过 `launchctl setenv GRSAI_API_KEY '新 key'`，并完全退出重开 app。
- 标题失败但没写入：这是安全策略；提高配置页的“每行最多修正次数”，或点击历史里的 `重试空白行`。
- 图片请求失败：worker 会自动改用文本重试；如果大量出现，检查当前模型是否支持 `image_url` 和 `data:image/webp;base64,...`。
- 输出打不开：先跑 `unzip -t 输出文件.xlsx`；如果压缩结构坏了，优先检查 `copy_archive_with_modified_sheet()` 和 sheet XML 写回逻辑。
- 生成速度慢：优先把并发调到 `3`；`5` 可能更快，也更容易遇到平台限流或图片请求失败。
