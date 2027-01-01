# 开发与构建

[项目首页](../README.md) · [使用指南](USAGE.md) · [iOS 构建](IOS.md) · [数据与隐私](PRIVACY.md)

## 从干净目录开始

同频是单个 Flutter 应用。仓库根目录包含 `pubspec.yaml` 和三个平台工程。克隆后从根目录运行其余命令。

```sh
git clone https://github.com/shawude/AirSub.git
cd AirSub
flutter --version
flutter doctor -v
python -B tool/prepare_emoji.py
flutter pub get
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
```

如果 Git 设置过地址重写，先用 `git ls-remote --get-url https://github.com/shawude/AirSub.git` 检查实际目标，避免把私有仓库交给第三方镜像。

### Emoji 规范

- 聊天、输入、引用、搜索、收藏和图片编辑统一使用 Apple Emoji 风格。iOS 使用系统正文和 Apple 彩色表情，版本跟随系统。Windows 和 Android 使用固定图稿，普通数字和文字优先由正文主字体渲染。Windows 编辑器自绘混排使用 `AppEmoji.fallback`，独立表情使用 `AppEmoji.family`。
- 位图字体中用于键帽组合的数字、星号和井号没有独立图形。避免将它注册成全平台字体。仅在 Windows 和 Android 打包对应资源，并在这些平台的 Flutter 引擎启动时加载。iOS 打包检查会拒绝包含此字体的安装包。模拟器冷启动还会检查浅色及深色主题中数字、符号和表情的真实像素。
- 普通消息原样保留 Unicode，包含肤色修饰符、区域指示符、变体选择符和零宽连接符。选字、复制、搜索、存储及传输都保留原文。图片标注在导出时合成像素。配对码使用相同来源的十个高清图案，保留数字映射、顺序和读屏标签。
- 首次构建需要 Python 3.9 或以上版本及 Flutter 自带的 Dart。运行 [准备脚本](../tool/prepare_emoji.py) 会校验并缓存 [固定版本数据和图集](https://github.com/iamcal/emoji-data/tree/e77759c296ed37beb0dbd63908b43d8619509c6d) 及 [FontTools 4.59.1](https://pypi.org/project/fonttools/4.59.1/)，将 3,946 个表情和组合打进 Windows 和 Android 使用的 `assets/airsub-emoji.ttf`。脚本支持 `--dart <路径>` 与 `--offline`。三端共用独立的 `assets/pairing-*.png`。源码仓库只保存构建逻辑。
- 图稿版权归 Apple Inc. 所有。[Apple 审核指南第 4.5.6、5.2.5 条](https://developer.apple.com/app-store/review/guidelines/#apple-sites-and-services) 区分系统渲染的 Unicode 和随包内嵌的图稿，并限制在其他平台使用 Apple Emoji。[上游项目](https://github.com/iamcal/emoji-data#image-sets)提供的代码许可不涵盖 Apple 图稿。本地构建和校验不代表获得分发许可。

开发和云端构建使用 Flutter **3.50.4**，对应 Dart **3.14.4**。优先使用 Flutter 自带的 Dart。版本约束见 [pubspec.yaml](../pubspec.yaml)，已解析的依赖版本见 [pubspec.lock](../pubspec.lock)。

| 构建目标 | 环境与依赖 | 入口 |
| --- | --- | --- |
| Windows x64 或 ARM64 | 与目标架构相同的 Windows，Visual Studio 的「使用 C++ 的桌面开发」工作负载及 Windows SDK。ARM64 还需对应的 C++ 工具和原生 Flutter SDK | [环境准备](https://docs.flutter.dev/platform-integration/windows/setup) |
| Android | Android SDK 37、支持 Java 17 的 JDK、NDK。当前 Flutter 默认使用 NDK 28.2.13676358，最低系统 API 为 24 | [环境准备](https://docs.flutter.dev/platform-integration/android/setup) · [项目配置](../android/app/build.gradle.kts) |
| iPhone 和 iPad | GitHub Actions、Codemagic，或安装 Xcode 和模拟器运行时的 Mac | [云端与本地构建步骤](IOS.md) |

## 目录与职责

| 路径 | 内容 |
| --- | --- |
| [lib/main.dart](../lib/main.dart) | Flutter 应用入口，初始化目录、密钥、数据库和控制器 |
| [lib/standby.dart](../lib/standby.dart) | Windows 轻量托盘的独立 Dart 入口 |
| [lib/particle_lab.dart](../lib/particle_lab.dart) · [particles](../lib/src/particles/) | 粒子演示入口、绘制与性能测量 |
| [lib/src/controller.dart](../lib/src/controller.dart) · [session](../lib/src/session/) | 设备切换、待发队列、阅后消息、回执、清理和后台状态 |
| [lib/src/network](../lib/src/network/) | 局域网发现、配对、TLS 会话、文件传输与断点 |
| [lib/src/data](../lib/src/data/) | 消息模型、加密存储、通知合并、传输速率、系统日志和平台通道 |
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

Flutter 按构建机架构输出到 `build\windows\x64\runner\Release` 或 `build\windows\arm64\runner\Release`。界面和托盘使用同一架构。手工复制时保留整个目录，包括 `data`、托盘进程和 DLL。

### 生成单文件 EXE

在项目根目录用 PowerShell 运行[本机打包脚本](../tool/windows/build_packages.ps1)。脚本读取已保存的本地代码，按需用临时盘符处理中文路径，在 `build/` 内隔离编译，测试网卡优先级、托盘加密存储和回环传输。成功后自动清理本次中间目录。用 `-Offline` 只从本机恢复 Dart 依赖，`-KeepBuild` 可保留本轮构建目录。

```powershell
.\tool\windows\build_packages.ps1
```

如需验证文件选择、另存为和防火墙状态查询，可在上面的命令后加 `-CheckFileDialogs`。已有干净的原生 Release 目录时，也可直接运行[打包脚本](../tool/windows/package.ps1)。以下以 x64 和版本 0.1.6 为例，`-Architecture` 用于校验产物，不会跨架构编译。

```powershell
.\tool\windows\package.ps1 -Architecture x64 -IncludeRuntime
.\dist\Release\v0.1.6\Windows\AirSub-v0.1.6-windows-x64.exe --verify
```

脚本从 Visual Studio 选择目标架构的 VC++ 运行库，逐个校验程序、DLL 和 Dart 快照，每种架构只输出单文件 EXE 和同名 `.sha256`，运行文件内嵌在 EXE 中。单文件启动器依赖 .NET Framework，ARM64 使用支持原生 Arm64 的 [4.8.1](https://learn.microsoft.com/en-us/dotnet/framework/whats-new/)。`--verify` 只测试解包，不启动聊天会话，也不访问本机运行缓存。

没有 ARM64 电脑时，可在 [Windows · ARM64](https://github.com/shawude/AirSub/actions/workflows/windows-arm64.yml) 点「Run workflow」。[工作流](../.github/workflows/windows-arm64.yml)只接受手动触发，在 Windows 11 ARM64 上编译和验证，临时产物保留 1 天。下载 GitHub 构建产物后，含有 EXE 和同名校验文件的目录可以直接传给 `--windows-arm64`。

### 单文件启动器的缓存清理

[启动器](../tool/windows/Portable.cs)用内嵌运行包摘要的前 24 个十六进制字符区分构建。成功启动客户端后，[缓存维护逻辑](../tool/windows/RuntimeCache.cs)在缓存目录内记录包内文件的相对路径、摘要和启动时间。保留当前构建及最近启动的另一个构建。旧启动器没有使用记录，首次迁移时按目录创建时间选择保留项。

清理前逐个核对运行目录，独占检查全部文件。主进程或托盘仍在运行、另一个启动器正在解压、目录含链接、文件被修改或存在未知内容时，跳过整份缓存。清理失败不影响启动，后续启动再试。可在 Windows 上运行 `.\tool\windows\test_runtime.ps1`，在隔离目录复测版本切换、旧版迁移、文件占用、链接和用户数据保护。

### 窗口和托盘如何交接

关闭到托盘后，界面先暂停动画并收缩图片缓存。空闲约 26 秒后，Dart 和原生窗口共同判断能否交接。对方离线、已配对、无活动传输和未保存的界面状态时，界面进程才会关闭数据库和监听端口，再由轻量进程接手。恢复时先等待在途操作完成。托盘仍使用相同的配对、历史库、系统通知和网卡选择规则。

测试时区分前台、在线托盘和离线托盘。记录进程名、工作集、专用内存与采样时刻，确认同一设备只有一个监听端。恢复后还需检查未读数、草稿和接收文件。相关代码见 [窗口资源管理](../lib/src/ui/memory.dart)、[进程交接](../windows/runner/standby_launcher.cpp) 和 [托盘入口](../lib/standby.dart)。

## Android

```sh
flutter devices
flutter build apk --release
```

在 `flutter devices` 中确认测试目标，再将 `flutter run -d <device-id>` 中的占位符替换成实际设备 ID 后调试。上面的构建命令会生成通用 APK。测试版只需这个通用包。正式版还需从同一份源码构建两个 ARM 分包。

```sh
flutter build apk --release --split-per-abi --target-platform=android-arm,android-arm64
```

确认 `build/app/outputs/flutter-apk/` 同时包含 `app-release.apk`、`app-armeabi-v7a-release.apk` 和 `app-arm64-v8a-release.apk`。`--android-dir` 接收这三个文件所在的目录。

Flutter 在首次构建时按需生成 Gradle 启动脚本、包装器 JAR 和 `local.properties`。仓库保留 [Gradle 版本配置](../android/gradle/wrapper/gradle-wrapper.properties)。首次完整构建需下载 Gradle 及其依赖。

> **签名提醒**　当前 Android Release 配置使用调试签名，适合本地验证。对外分发前需要单独配置自己的正式签名。覆盖安装时请保持签名身份一致，勿将签名材料提交到 Git。

## iOS

从 [GitHub Actions](../.github/workflows/ios-unsigned.yml) 或 [Codemagic](../codemagic.yaml) 手动启动未签名构建。两者共用 macOS 脚本。完整模式包含 Flutter 检查、原生测试与模拟器冷启动。对已验证的客户端，可在 GitHub 勾选 `quick_build` 或在 Codemagic 选择 `ios-quick`，直接执行打包工具自测和真机包构建。详见 [iOS 构建与真机验收](IOS.md)。Windows 上的目标资源编译无法验证 Apple SDK 或生成可安装的应用。

## 统一整理和校验安装包

版本来自 [pubspec.yaml](../pubspec.yaml)。本机临时文件放在 `build/`，归档和本机工具分别放在 `artifacts/` 和 `work/`。这三个目录和 `dist/` 都由 Git 忽略。`flutter clean` 会清理构建目录，先把需要的包整理到 `dist/`。

### 测试版

`Debug` 表示交付目录。各端仍用 Release 模式编译，同一提交、版本和构建号只出以下四个文件，直接平铺在目录中。

| 文件 | 平台 |
| --- | --- |
| `dist/Debug/AirSub-v0.1.6-windows-x64.exe` | Windows x64 |
| `dist/Debug/AirSub-v0.1.6-windows-arm64.exe` | Windows ARM64 |
| `dist/Debug/AirSub-v0.1.6-android-all-test.apk` | Android 通用包，含 ARM64、ARMv7 和 x86_64 |
| `dist/Debug/AirSub-v0.1.6-ios-arm64-unsigned.ipa` | iPhone 和 iPad，需自行签名 |

按现有版本顺延，同时更新 `pubspec.yaml`、`lib/src/data/app_version.dart` 及更新提示测试样例。同一版测试重编和正式归档沿用版本号。先运行格式、静态分析、串行 Flutter 回归与平台测试，在同一提交上通过 Windows ARM64 工作流勾选 `test_build`，并运行 iOS 未签名工作流。将下载的产物解到 `build/imports/`，输入路径按实际位置调整。

```powershell
.\tool\windows\build_packages.ps1 -TestBuild
flutter build apk --release
python -B tool/packages.py --debug --windows-arm64 build/imports/arm64/Debug --android-dir build/app/outputs/flutter-apk --ios-unsigned build/imports/ios/AirSub-iOS-unsigned.ipa
python -B tool/packages.py --debug --check
```

核验架构、版本、APK 签名和可用的下载摘要后，只交付上面四个安装包。测试目录中不放分架构 APK、摘要文件、ZIP、额外说明或子目录。单独重编桌面端时也可给 `package.ps1` 传 `-TestBuild`。打包不会创建标签或发布更新。

### 正式版

[整理工具](../tool/packages.py)使用 Python 3。首次整理需要同一版本的全部 6 个包。以版本 0.1.6 为例，先完成上面的 Windows x64 打包和 Android 两次构建。将直接包含 ARM64 EXE 和同名 `.sha256` 的目录传给 `--windows-arm64`。将未签名 IPA 和同名 `.sha256` 放在一起。按实际路径调整参数，在仓库根目录执行以下命令。

```powershell
python -B tool/packages.py --windows-arm64 build/imports/arm64/v0.1.6/Windows --android-dir build/app/outputs/flutter-apk --ios-unsigned build/imports/ios/AirSub-iOS-unsigned.ipa
python -B tool/packages.py --check
```

| `dist/Release/v0.1.6/` 内的相对路径 | 用途 |
| --- | --- |
| `Windows/AirSub-v0.1.6-windows-x64.exe` | x64 Windows 单文件程序 |
| `Windows/AirSub-v0.1.6-windows-arm64.exe` | ARM64 Windows 单文件程序 |
| `Android/AirSub-v0.1.6-android-armeabi-v7a-test.apk` | Android ARMv7 分包 |
| `Android/AirSub-v0.1.6-android-arm64-v8a-test.apk` | Android ARM64 分包 |
| `Android/AirSub-v0.1.6-android-all-test.apk` | Android 通用包，包含 ARM64、ARMv7 和 x86_64 |
| `iOS/AirSub-v0.1.6-ios-arm64-unsigned.ipa` | iOS 真机构建，需要自行签名 |

每个包旁有一份同名 `.sha256`，版本目录中的 `SHA256SUMS.txt` 汇总 6 个包的相对路径和摘要。整理工具还会创建预留的 `Linux/` 目录，其中的文件不计入清单。更新单个平台时只传该平台的参数，其余包从当前版本目录读取。只在本机打包 Windows 时，无需运行跨平台整理工具。

导入 Android 包时，如果 `ANDROID_HOME` 或 `ANDROID_SDK_ROOT` 指向的 SDK 包含可用的 Build Tools，工具会调用 Android Build Tools 和 Java 核对包名、版本及调试签名，并检查三个 APK 的签名证书是否一致。缺少这些工具时需另行核对。`--check` 仅读取已整理目录，检查包结构、平台目录和校验值，不执行导入或上传。

在版本目录中执行 `Get-FileHash -Algorithm SHA256 .\Windows\AirSub-v0.1.6-windows-x64.exe` 可与对应摘要比对。在支持 `sha256sum` 的环境下，可运行 `sha256sum -c SHA256SUMS.txt` 一次核验全部 6 个包。

## 发布客户端更新

[更新客户端](../lib/src/data/release_client.dart)请求 `https://api.github.com/repos/shawude/AirSub/releases/latest`。只接受正式版，逐段比较三段数字版本，不把内部构建号作为新版本提示的依据。404 表示当前没有可用发布。仅推送提交、创建 Git 标签或上传 Actions 临时产物不会触发客户端更新。

1. 同步提高 [pubspec.yaml](../pubspec.yaml) 和 [app_version.dart](../lib/src/data/app_version.dart) 中的版本号、构建号。Android 保持包名和签名一致。更换通用包与分架构包时，检查设备上实际的 versionCode，注意 Gradle 分架构构建可能附加偏移值。
2. 生成并校验安装包。使用 [GitHub Releases](https://github.com/shawude/AirSub/releases) 建立草稿，标签用 `vX.Y.Z`，把面向用户的更新内容写在发布正文。客户端按纯文本显示，建议每条改动单独一行。
3. 把下表中需要分发的安装包作为单独附件上传，保留精确文件名。优先使用 GitHub 返回的 SHA-256 摘要。若该字段缺失，需提供与安装包同名、追加 `.sha256` 的附件或归档工具生成的 `SHA256SUMS.txt`。上传完毕再发布为最新正式版。

| 系统 | 发布附件命名 |
| --- | --- |
| Windows | `AirSub-vX.Y.Z-windows-x64.exe` 或 `AirSub-vX.Y.Z-windows-arm64.exe` |
| Android | `AirSub-vX.Y.Z-android-arm64-v8a.apk`、`AirSub-vX.Y.Z-android-armeabi-v7a.apk`、`AirSub-vX.Y.Z-android-all.apk`，也兼容仓库当前带 `-test.apk` 后缀的包 |
| iOS | 打开该版本发布页，由用户按说明下载及签名 |

客户端只从指定仓库及 GitHub 的发布资源域名取包，单个安装包最大 256 MiB。直接安装会再次检查本地文件。Windows 核对原启动器、目标架构、版本和启动包完整性，先暂存新版再请求退出，替换或启动失败时尝试恢复。Android 额外核对包名、签名和构建号。校验摘要与发布包同源，发布权限和签名密钥都需要妥善保管。

在仓库根目录运行 `flutter test --no-pub --concurrency=1 test/data/release_client_test.dart test/session/update_preferences_test.dart test/ui/update_ui_test.dart`。Windows 的 x64 Visual Studio Developer PowerShell 可运行 `.\tool\windows\test_update.ps1`，用隔离测试程序检查替换、回滚和版本拒绝。正式发布前另用独立的测试设备验证真实安装与数据保留。

## 系统日志约定

[SystemLog](../lib/src/data/system_log.dart) 供 Flutter 客户端与独立托盘共用。用 `record` 记录事件，异常走 `failure`。事件与结果使用 `LogEvent` 和 `LogCode` 的固定值，不传入自由文本。新增事件时保持已发布的枚举名稳定，中文展示名可单独调整。高频事件可指定 `throttle: true`，同一事件和结果在 30 秒内只记录一次。记录条数不能用于统计消息数量。

本机文件命名为 `diagnostics/events-YYYY-MM-DD.log`。写入按顺序分批处理，单个待写批次最多缓存 256 条，溢出时优先保留错误并用 `overflow` 事件记录跳过条数。退出或交接时等待 `close()` 完成。磁盘不可用时保留最近 128 条内存记录。

[ZIP 导出](../lib/src/data/log_archive.dart)从经过字段校验的快照生成，文件名为 `AirSub-log-YYYYMMDDTHHMMSSZ.zip`。所有时间使用 UTC，文本为 UTF-8，换行为 LF。压缩包根目录只有三个文件。

| 文件 | 内容 |
| --- | --- |
| `manifest.json` | `schema` 为 `airsub.log.v1`。含应用版本 `app`、平台 `platform`、架构 `abi`、导出时间 `exportedAt`、来源 `source`（`disk` 或 `memory`）、最早和最晚时间 `firstAt`、`lastAt`、总条数 `entries` 及分级计数 `levels` |
| `events.log` | 与本机相同的 JSON Lines 格式。每行必含 ISO 8601 时间 `at`、级别 `level`（`info`、`warning`、`error`）、进程 `process`（`app`、`tray`）、事件 `event` 和结果 `code`。可选整数为 `osCode`、`count`、`elapsedMs` |
| `report.log` | 中文概览和逐条日志。每条按时间、级别、进程、事件、结果、附加数值排列 |

## 群聊实现与联测

私聊维持原来的单选会话。群聊和名单同步复用 TCP 47871，TLS 通过 ALPN 选择 `airsub-member/1` 或 `airsub-roster/1`。原私聊不协商这两个协议。已配对的两端在通过认证后更新对方的群聊证书指纹。旧配对重连一次即可补全这个字段。

- [名单与成员](../lib/src/network/groups.dart)将名单版本、每条成员连接的独立随机凭据、退群标记和待同步变更一起写入设备保险库。群主给每台设备下发与它有关的连接凭据。其他设备的私聊配对材料不会进入群名单。
- [群聊连接](../lib/src/network/group_transport.dart)按成员编号确定连接方向，发起端核对目标证书，接收端验证随机挑战。接收端根据已认证的连接识别群聊和发言成员。两名成员可在群主离线时自行重连。文件复用现有分帧、落盘确认和断点机制，断点按群内连接隔离。
- [会话与队列](../lib/src/session/groups.dart)按群和收件人分别发送。每条消息保存发件人、发送时的收件人及其状态。重试跳过已送达或离群的成员。重新入群会分配新编号。阅后即焚、转为阅后消息和双方删除仅限私聊。

在项目根目录运行以下测试。回环使用独立的数据目录和端口，覆盖群主离线、重启、成员变更、队列、回执及三个目标平台的组件交互。

```sh
flutter test --no-pub --concurrency=1 test/network/group_link_test.dart test/session/group_chat_test.dart test/ui/group_chat_ui_test.dart test/data/message_alerts_test.dart
dart tool/group_mesh_check.dart 8
```

[群聊回环检查](../tool/group_mesh_check.dart)接受 3～32 台设备。所有成员先互发一次，群主离线后其余成员再互发一次，核对每条消息的会话、发送人、接收人和正文。32 台设备对应 496 条连接，前后两轮共 992 + 930 次投递。

跨设备验收时，将群主与另外两台设备分别配对，后两台互不配对。在群聊页确认三台在线，退出群主应用并重启一名成员，验证剩余两端互发文字和附件。再恢复群主，检查离线补发、已读数、文件内容和私聊记录。切换网络后再验证地址更新。回环测试无法覆盖 Wi-Fi 隔离策略和移动系统挂起。

## 按改动选择验证

[配对与项目回归](../.github/workflows/checks.yml)在主分支推送和拉取请求时自动运行，也可手动触发。它检查格式、静态分析、Flutter 全量测试、托盘回环和各平台打包工具，不上传安装包。iOS 原生编译及模拟器测试仍由 [iOS 完整构建](IOS.md) 执行。

只复查配对和权限时，在仓库根目录运行以下命令。网络测试使用本机回环，系统授权使用模拟通道。最后在两台设备上验证相机识别、系统弹窗和跨设备通信。

```sh
flutter test --no-pub --concurrency=1 test/network test/ui/pairing_ui_test.dart test/ui/pairing_comparison_test.dart test/ui/permission_guide_test.dart test/ui/ios_first_run_test.dart
```

连接方向由本次会话决定。各端都监听 TCP 47871，支持主动连接和接入。已有配对通过已存证书指纹沿用初次连接方向，避免双方重复拨号。配对协议仍使用六位核对值。界面按位映射为固定表情，读屏按顺序朗读名称。扫码由出示方单端确认，手动地址与附近设备需要双方确认。

Windows 与 Android 保留 UDP 47871 广播，同时通过系统 DNS-SD 发布服务供 iOS 查找。iOS 浏览并发布 `_airsub._tcp`，只向解析到的局域网地址发起发现单播。发现结果只作为连接线索。[双向回环测试](../test/network/peer_link_test.dart)模拟 Bonjour 地址，覆盖三端共九种方向，不能替代同一 Wi-Fi 下的真机发现测试。

| 改动 | 推荐命令 |
| --- | --- |
| 存储、通知、速率 | `flutter test --no-pub test/data` |
| 系统日志和 ZIP 导出 | `flutter test --no-pub test/data/system_log_test.dart test/ui/system_log_ui_test.dart` |
| 发现、配对、文件传输 | `flutter test --no-pub test/network` |
| 会话、离线队列、已读、阅后与清理 | `flutter test --no-pub --concurrency=1 test/session` |
| 布局、键盘、交互、动效 | `flutter test --no-pub --concurrency=1 test/ui` |
| 粒子系统和调试面板 | `flutter test --no-pub test/particles` |
| Windows 运行缓存与启动器 | `.\tool\windows\test_runtime.ps1` |
| 独立托盘逻辑与条件导入 | `dart tool/windows/standby_check.dart` |
| 本地打包与 SHA-256 | `python -B -m unittest discover -s tool -p "test_packages.py"` |
| iOS 打包辅助工具 | `python -B -m unittest discover -s tool/ios -p "test_*.py"` |

- 跨模块改动建议执行完整套件。Flutter 测试使用界面进程的适配器，改动共享控制器或系统接口后还需单独运行托盘测试。桌面窗口测试需要 Windows，原生 iOS 测试需要 Xcode。
- `dart run tool/transfer_benchmark.dart 64 5` 使用临时目录和本机回环，双向各预热后测试 5 轮，每轮 64 MiB。计时到接收端落盘应答，并验证内容摘要。结果不代表 Wi-Fi 实际吞吐量。
- 调整原生通道时，同时核对 Dart 调用、对应平台实现和失败路径。涉及配对、回执、通知或附件时，补一次双端验证并说明使用的是回环、模拟器还是真机。
