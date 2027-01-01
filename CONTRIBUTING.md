# 参与 Life · OS 2.0 个人版开发

1. 从 [`main` 获取工程](docs/resuming-development.md)，在独立分支中修改。说明具体场景、原有行为与期望结果。
2. 用 [Preview](docs/building.md) 和合成任务开发。将本机签名配置保存在 `Config/Local.xcconfig`，不要提交凭据、描述文件、数据库、备份、个人截图或含私人信息的日志。
3. 修改任务、图片、日历或 Agent 时补充相应的回归用例。按 [README 的回归检查](README.md#回归检查)运行测试。需要双端验证时使用隔离的测试数据。
4. 在 PR 中注明实际测试的系统、设备和结果，分别列出编译、模拟器与真机检查。文档变更请核对中英文 README 中的命令、路径和链接。
5. 贡献遵循仓库的 [MIT 许可证](LICENSE)。新增资源请注明来源与许可，不复制其他应用的专有代码、图标或截图。

## English

Start from `main` and use synthetic tasks in Preview. Keep local signing settings, backups and private data out of commits. Add a regression test for the behavior you change and run the [relevant checks](README.en.md#regression-checks). Describe the issue, the change and what you verified on each platform. Keep both READMEs aligned. Contributions are under MIT. Credit new assets and dependencies.
