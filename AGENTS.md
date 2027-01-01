# 同频应用规范

Windows、Android、iOS 的应用内 Emoji 统一使用 Apple 风格。iPhone 和 iPad 使用系统自带的 Apple Emoji 和正文回退链，不打包或注册桌面位图字体。Windows 和 Android 使用项目固定版本的图稿。聊天、输入框、引用、搜索和收藏继承 `makeTheme` 的字体栈。Windows 自绘混排使用 `AppEmoji.fallback`，独立表情使用 `AppEmoji.family`。配对核对页保留同源高清图片和原有数字映射。

保持普通消息中的 Unicode 原文、肤色、变体选择符和连接序列完整。修改表情或文本渲染时，一并检查普通数字、组合表情、选字和复制。构建方法和 Apple 使用限制见 [Emoji 规范](docs/DEVELOPMENT.md#emoji-规范)。

## 编译与测试规范

- 各端使用同一提交和同一版本，按已有版本号顺延。同步更新 `pubspec.yaml` 与 `lib/src/data/app_version.dart`。同一版的测试、重编和正式归档共用版本号。
- 正式版沿用原打包规则，放入 `dist/Release/v<版本号>/<平台>/`。保留 Windows x64 和 ARM64 单文件 EXE，Android ARMv7、ARM64、all 三个 APK，iOS ARM64 未签名 IPA，逐包摘要、汇总清单及 Linux 预留目录。
- 测试版使用 Release 编译模式，每版只交付 Windows x64 和 ARM64 两个 EXE、Android all 通用 APK、iOS ARM64 未签名 IPA。四个文件直接放在 `dist/Debug/`，不要另建子目录或附加 ZIP、分包、摘要、日志和说明文件。
- 编译前检查格式、静态分析、串行 Flutter 回归及相关原生测试。出包后按[归档说明](docs/DEVELOPMENT.md#统一整理和校验安装包)检查版本、架构、签名和完整性。正式版用 `python -B tool/packages.py --check`，测试版用 `python -B tool/packages.py --debug --check`。临时文件放在 `build/`，仅编译不触发 GitHub Release。
