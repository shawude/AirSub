# 开发与构建

[项目首页](../README.md) · [使用指南](USAGE.md) · [iOS 构建](IOS.md) · [数据与隐私](PRIVACY.md)

## 从干净目录开始

同频是单个 Flutter 应用。仓库根目录包含 `pubspec.yaml` 和三个平台工程。克隆后从根目录运行其余命令。

```sh
git clone https://github.com/shawude/AirSub.git
cd AirSub
flutter --version
flutter doctor -v
flutter pub get
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
```

如果 Git 设置过地址重写，先用 `git ls-remote --get-url https://github.com/shawude/AirSub.git` 检查实际目标，避免把私有仓库交给第三方镜像。

开发和云端构建使用 Flutter **3.50.4**，对应 Dart **3.14.4**。优先使用 Flutter 自带的 Dart。版本约束见 [pubspec.yaml](../pubspec.yaml)，已解析的依赖版本见 [pubspec.lock](../pubspec.lock)。

| 构建目标 | 环境与依赖 | 入口 |
| --- | --- | --- |
| Windows x64 | Windows、Visual Studio 的「使用 C++ 的桌面开发」工作负载及 Windows SDK | [环境准备](https://docs.flutter.dev/platform-integration/windows/setup) |
| Android | Android SDK 37、支持 Java 17 的 JDK、NDK。当前 Flutter 默认使用 NDK 28.2.13676358，最低系统 API 为 24 | [环境准备](https://docs.flutter.dev/platform-integration/android/setup) · [项目配置](../android/app/build.gradle.kts) |
| iPhone 和 iPad | GitHub Actions、Codemagic，或安装 Xcode 和模拟器运行时的 Mac | [云端与本地构建步骤](IOS.md) |

## 目录与职责

| 路径 | 内容 |
| --- | --- |
| [lib/main.dart](../lib/main.dart) | Flutter 应用入口，初始化目录、密钥、数据库和控制器 |
| [lib/standby.dart](../lib/standby.dart) | Windows 轻量托盘的独立 Dart 入口 |
| [lib/src/controller.dart](../lib/src/controller.dart) · [session](../lib/src/session/) | 设备切换、待发队列、阅后消息、回执、清理和后台状态 |
| [lib/src/network](../lib/src/network/) | 局域网发现、配对、TLS 会话、文件传输与断点 |
| [lib/src/data](../lib/src/data/) | 消息模型、加密存储、通知合并、传输速率和平台通道 |
| [lib/src/runtime](../lib/src/runtime/) | Flutter 和独立 Dart 运行时的适配，托盘原生接口 |
| [lib/src/ui](../lib/src/ui/) | 聊天界面、设备列表、附件、设置和交互动画 |
| [android](../android/) · [ios](../ios/) · [windows](../windows/) | 各平台工程与原生实现 |
| [assets](../assets/) · [shaders](../shaders/) | 应用内头像、插画和着色器 |
| [test](../test/) | 按模块组织的 Dart 与 Flutter 回归测试 |
| [tool](../tool/) | 构建、打包、回环和性能验证工具 |
| [docs](./) | 使用、开发、平台构建、隐私说明和文档图片 |

## Windows

```powershell
flutter run -d windows
flutter build windows --release
```

Release 目录为 `build\windows\x64\runner\Release`。CMake 同时构建界面与托盘。保留 `airsub.exe`、`airsub_tray.exe`、`airsub_tray.dll`、`flutter_windows.dll`、`data` 及其他运行依赖，复制单个主程序将无法完整运行。

### 单文件便携版

检查 Release 目录中只有预期运行文件。向未安装 VC++ 运行库的电脑分发时，先准备所需的运行库。用 PowerShell 在根目录执行以下命令。

```powershell
.\tool\windows\package.ps1 -ReleaseDirectory .\build\windows\x64\runner\Release
.\dist\AirSub-Windows-x64.exe --verify
```

[打包脚本](../tool/windows/package.ps1)使用 .NET Framework 的 C# 编译器，默认输出 `dist\AirSub-Windows-x64.exe`。脚本会运行一次 `--verify`，可用第二条命令单独复查解包。`--verify` 不启动聊天会话。

### 窗口和托盘如何交接

关闭到托盘后，界面先暂停动画并收缩图片缓存。空闲约 26 秒后，Dart 和原生窗口共同判断能否交接。手机离线、已配对、无活动传输和未保存的界面状态时，界面进程才会关闭数据库和监听端口，再由轻量进程接手。恢复时先等待在途操作完成。托盘仍使用相同的配对、历史库、系统通知和网卡选择规则。

测试时区分前台、在线托盘和离线托盘。记录进程名、工作集、专用内存与采样时刻，确认同一设备只有一个监听端。恢复后还需检查未读数、草稿和接收文件。相关代码见 [窗口资源管理](../lib/src/ui/memory.dart)、[进程交接](../windows/runner/standby_launcher.cpp) 和 [托盘入口](../lib/standby.dart)。

## Android

```sh
flutter devices
flutter build apk --release
```

在 `flutter devices` 中确认测试目标，再将 `flutter run -d <device-id>` 中的占位符替换成实际设备 ID 后调试。APK 默认输出在 `build/app/outputs/flutter-apk/app-release.apk`。

Flutter 在首次构建时按需生成 Gradle 启动脚本、包装器 JAR 和 `local.properties`。仓库保留 [Gradle 版本配置](../android/gradle/wrapper/gradle-wrapper.properties)。首次完整构建需下载 Gradle 及其依赖。

> **签名提醒**　当前 Android Release 配置使用调试签名，适合本地验证。对外分发前需要单独配置自己的正式签名。覆盖安装时请保持签名身份一致，勿将签名材料提交到 Git。

## iOS

从 [GitHub Actions](../.github/workflows/ios-unsigned.yml) 或 [Codemagic](../codemagic.yaml) 手动启动未签名构建。两者共用 macOS 脚本。完整模式包含 Flutter 检查、原生测试与模拟器冷启动。对已验证的客户端，可在 GitHub 勾选 `quick_build` 或在 Codemagic 选择 `ios-quick`，直接执行打包工具自测和真机包构建。详见 [iOS 构建与真机验收](IOS.md)。Windows 上的目标资源编译无法验证 Apple SDK 或生成可安装的应用。

## 按改动选择验证

| 改动 | 推荐命令 |
| --- | --- |
| 存储、通知、速率 | `flutter test --no-pub test/data` |
| 发现、配对、文件传输 | `flutter test --no-pub test/network` |
| 会话、离线队列、已读、阅后与清理 | `flutter test --no-pub --concurrency=1 test/session` |
| 布局、键盘、交互、动效 | `flutter test --no-pub --concurrency=1 test/ui` |
| 独立托盘逻辑 | `dart tool/windows/standby_check.dart` |
| iOS 打包辅助工具 | `python -B -m unittest discover -s tool/ios -p "test_*.py"` |

- 跨模块改动建议执行完整套件。桌面窗口测试需要 Windows，原生 iOS 测试需要 Xcode。
- `dart run tool/transfer_benchmark.dart 64 5` 使用临时目录和本机回环，双向各预热后测试 5 轮，每轮 64 MiB。计时到接收端落盘应答，并验证内容摘要。结果不代表 Wi-Fi 实际吞吐量。
- 调整原生通道时，同时核对 Dart 调用、对应平台实现和失败路径。涉及配对、回执、通知或附件时，补一次双端验证并说明使用的是回环、模拟器还是真机。
