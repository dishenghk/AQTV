# Contributing to AQTV

欢迎提交 Issue 和 Pull Request！

## 开发流程

1. Fork 本仓库并克隆到本地。
2. 运行 `./scripts/bootstrap.sh` 拉取 `KSPlayer` / `FFmpegKit` 并生成 Xcode 工程。
3. 提交 PR 前请确保：
   - 所有单元测试通过（`xcodebuild test`）；
   - 未将 `AQTV/Resources/QuarkSecrets.plist`、个人 `DEVELOPMENT_TEAM` 或第三方版权素材提交到仓库；
   - 新增的核心逻辑（缓存、解析、排序、网络模型等）附带单元测试。
