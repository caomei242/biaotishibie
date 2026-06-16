# AI 识图生成标题系统协作约定

## 项目边界

- 本仓库只放 `TmallTitleGenerator` 相关源码、worker、测试、脚本、图标和文档。
- 不要把其他项目或本机临时文件混入本仓库。
- 改动前先跑 `git status --short`，不要回滚用户未要求处理的改动。

## 安全规则

- API key 只允许通过环境变量 `GRSAI_API_KEY` 读取。
- 不要把真实 API key 写进代码、测试、日志、状态卡、文档、表格或 git。
- 本地配置和历史不得保存完整 prompt payload、图片 base64 或 API key。

## Python 执行静默日志

- 运行任何 `python`、`python3`、`python -m`、`python3 -m` 或等价 Python 命令时，默认把 stdout/stderr 重定向到 `.codex_py_logs/py-run-YYYYMMDD-HHMMSS.log`。
- 前台最多展示退出码和日志路径。

示例：

```bash
mkdir -p .codex_py_logs
ts=$(date +"%Y%m%d-%H%M%S")
log=".codex_py_logs/py-run-$ts.log"

python3 -m unittest Tests/TmallTitleGeneratorWorkerTests/test_tmall_title_worker.py >"$log" 2>&1
exit_code=$?

printf 'python exit=%s log=%s\n' "$exit_code" "$log"
```

## 验证命令

```bash
swift test --filter TmallTitleGeneratorCoreTests
swift test
script/build_tmall_title_generator.sh --build-only
```
