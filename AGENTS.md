# 中转站钱包保镖

## 应用更新

- 用户日常打开的固定入口是项目根目录下的 `dist/中转站钱包保镖.app`。应用功能或界面改动完成后，用 `scripts/build_app.sh` 更新这个路径，并检查应用签名。默认直接运行 `bash scripts/build_app.sh`；如果默认 `xcrun swiftc` 不可用，而本机存在 `$HOME/tools/swift-6.2/usr/bin/swiftc`，可改用 `RELAY_SWIFTC="$HOME/tools/swift-6.2/usr/bin/swiftc" bash scripts/build_app.sh`；若 Command Line Tools 的 SDK 与编译器不匹配（如 `SwiftBridging` 模块重复定义），用临时 `-resource-dir` 方案并把命令写进构建汇报，不要修改系统文件。
- 交付时直接链接这个应用。不要另建带版本号的应用或更新旧的 `dist/中转小嫂子.app`。同名 ZIP 用于分发。
