# 提交规范

[项目首页](README.md) · [开发与构建](docs/DEVELOPMENT.md) · [数据与隐私](docs/PRIVACY.md)

## 文件放在哪里

| 变更 | 位置 |
| --- | --- |
| 客户端入口、会话、传输、存储和界面 | `lib/`，按职责放入对应模块 |
| 系统接口、权限和平台工程 | `android/`、`ios/`、`windows/` |
| 应用运行时需要的图片和着色器 | `assets/`、`shaders/` |
| 回归测试 | `test/data/`、`test/network/`、`test/session/`、`test/ui/`、`test/particles/` |
| 构建、打包和基准测试 | `tool/`，平台专属工具放在对应子目录 |
| 操作说明、开发文档和示例图片 | `docs/`、`docs/images/` |
| 问题与合并请求模板 | `.github/` |

保留 `pubspec.lock`、`.metadata`、受版本管理的平台工程文件和依赖许可。使用 UTF-8，换行和缩进遵循 [.gitattributes](.gitattributes) 与 [.editorconfig](.editorconfig)。

**源码库不存放安装包和个人数据。** 本机构建使用 `build/`。正式版按[归档约定](docs/DEVELOPMENT.md#统一整理和校验安装包)放在 `dist/Release/v<版本号>/<平台>/`。测试版只将 Windows x64、ARM64 两个 EXE、Android all 通用 APK 和 iOS 未签名 IPA 直接放入 `dist/Debug/`。签名证书、私钥、描述文件、环境变量文件、聊天库、配对材料和运行日志留在本地。文档图片只使用示例数据。

## 应用内 Emoji

三端统一使用 Apple Emoji 风格。普通文字、输入框、消息选区和引用继承全局主题。iOS 由系统渲染正文和表情。Windows 表情选择器和自绘标注使用 `AppEmoji.family`，混排使用 `AppEmoji.fallback`，保留原始 Unicode 序列。配对页沿用同源高清图和固定顺序。新增界面遵守 [Emoji 规范](docs/DEVELOPMENT.md#emoji-规范)。

## 提交方式

采用 [Conventional Commits](https://www.conventionalcommits.org/zh-hans/v1.0.0/)。一次提交解决一个可以单独说明和验证的问题。标题写明范围与改动，正文交代原因、影响和验证结果，有未验证的平台时直接注明。

```text
fix(windows): 避免离屏窗口发送已读回执

窗口完全离开显示器后仍可能保留焦点。增加可见范围检查，
防止后台接收的消息被标为已读。

在 Windows 验证托盘收信、离屏恢复和再次打开会话。
```

常用类型包括 `feat`、`fix`、`perf`、`refactor`、`test`、`build`、`docs` 和 `chore`。涉及行为变更时，同步更新对应测试和使用说明。

## 提交前检查

1. 查看 `git status --short` 和 `git diff`，只暂存本次变更。重命名时同步更新导入、构建脚本、文档链接与命令示例。
2. 按[验证清单](docs/DEVELOPMENT.md#按改动选择验证)运行受影响的检查。Dart 改动可使用 `dart format --output=none --set-exit-if-changed lib test tool` 检查格式。
3. 查看 `git diff --cached --stat`，运行 `git diff --cached --check`。如有新文件，确认没有把密钥、真实聊天内容或构建目录加入索引。
4. 说明验证环境。Flutter 组件预览、本机回环、原生模拟器和真机结果分开记录，避免将单一环境的结果外推到其他平台。

## 反馈问题

请写明设备平台、客户端版本、是否在线、复现步骤和实际结果。涉及连接时，注明扫码、手动地址或附近发现。涉及已读、通知或内存时，区分前台、最小化、托盘和系统后台。附图前请遮挡个人资料、设备地址、二维码和消息正文。
