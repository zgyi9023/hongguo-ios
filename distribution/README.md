# 全能签订阅和应用内更新（红三方）

本仓库为红三方（上游 OOIUa/hongguo-ios 的改版）。当前仅发布 Mac 版，iOS 版暂未发布：

- `source.json` 为自有全能签源占位（`zgyi9023.hongguo-ios.source`），`apps` 暂为空；iOS IPA 发布后按上游发布流程生成条目再填入。订阅地址：`https://raw.githubusercontent.com/zgyi9023/hongguo-ios/hongsanfang/distribution/source.json`（加速线路加 `https://gh-proxy.com/` 或 `https://ghfast.top/` 前缀）。
- 应用内更新检查已切自有仓库：正式版清单为本目录 `update.json`（iOS 发布前不存在，检查会优雅报错、不影响使用）；Beta 清单读自有仓库预发布 Release 的 `update.json` 资产。Mac 版不走 IPA 更新流程，关于页指向 GitHub Releases 下载 zip 覆盖替换。
- 上游原 `distribution/` 说明与发布脚本（`scripts/generate-feeds.py` 等）保留作 iOS 发布时参考，其中仓库/Bundle ID 常量需在 iOS 首次发布前改自有值。
