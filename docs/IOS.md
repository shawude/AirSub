# 同频 iOS 客户端

同频使用 Flutter 3.50.4，iPhone 和 iPad 最低支持 iOS 15。工程入口在 [Runner.xcworkspace](../ios/Runner.xcworkspace)，云端工作流在 [codemagic.yaml](../codemagic.yaml)。签名证书、私钥和描述文件留在自己的签名环境中。

## 从 Windows 获取未签名 IPA

1. 将完整源码放在自己控制的私有 Git 仓库。仓库根目录应直接包含 `pubspec.yaml`、`codemagic.yaml`、`ios` 和 `tool`。已有源码仓库时无需另外上传压缩包。
2. 在 [Codemagic](https://codemagic.io/) 连接仓库，在应用中选择使用 `codemagic.yaml`，选择包含本次修改的分支。
3. 默认应用标识为 `dev.airsub.airsub`。若描述文件使用其他标识，在此次构建的环境变量里填写 `IOS_BUNDLE_ID`，例如 `com.example.airsub`。这里只需要标识字符串。后续覆盖安装保持相同的应用标识、签名团队和钥匙串访问组。
4. 手动选择工作流 `ios-unsigned` 并启动。没有配置推送触发、定时触发或发布。检查构建日志中的 Flutter、Xcode 和测试结果。
5. 在构建产物中下载 `AirSub-iOS-unsigned.ipa` 及其 `.sha256` 文件。核对后，再用本地签名工具连同内嵌框架一起签名。未签名 IPA 无法直接在 iPhone 上安装。描述文件和签名权限应与自己的设备和应用标识匹配。

Windows 可用以下命令计算下载文件的摘要，与随包的校验文件比对。

```powershell
Get-FileHash -LiteralPath .\AirSub-iOS-unsigned.ipa -Algorithm SHA256
Get-Content -LiteralPath .\AirSub-iOS-unsigned.ipa.sha256
```

## 构建流程会检查什么

| 环节 | 实际操作 | 输出或判定 |
| --- | --- | --- |
| Flutter | 解析依赖，静态分析，运行单元、组件与回环通信测试 | 失败时停止 |
| 原生代码 | 新建临时 iPhone 模拟器，编译 Debug 工程，执行 RunnerTests | `RunnerTests.log` 包括钥匙串、私密文件边界和媒体命名测试 |
| 冷启动 | 重装模拟器应用，检查进程、密钥文件和历史库初始化 | 保存 `iPhone-light.png` 和 `iPhone-dark.png`，供人工核对 |
| 真机目标 | 执行 `flutter build ios --release --no-codesign --no-pub` | 输出 `build/ios/iphoneos/Runner.app` |
| 打包 | 检查 iPhoneOS、ARM64、主程序、资源、内嵌框架、执行权限和签名材料 | 生成 `build/airsub-ios/AirSub-iOS-unsigned.ipa` 及 SHA-256 |

脚本只删除本次创建的临时模拟器。运行日志和截图可帮助排查故障。模拟器截图仍需人工确认布局，打包成功也不能代替签名安装和局域网真机测试。

有 Mac 时，可在安装 Xcode、iOS 模拟器运行时和对应 Flutter SDK 后，从仓库根目录执行同一套脚本。

```bash
IOS_BUNDLE_ID=com.example.airsub bash tool/ios/build_unsigned.sh
```

在 Xcode 手工调试时，可在忽略提交的 `ios/Flutter/Local.xcconfig` 写入 `AIRSUB_BUNDLE_ID = com.example.airsub`。云端脚本仅在指定 `IOS_BUNDLE_ID` 时临时覆盖该值。

## 本地 Windows 检查的范围

```powershell
flutter pub get
flutter analyze
flutter test --no-pub --concurrency=1
flutter build bundle --target-platform=ios --release --no-pub
python -B -m unittest discover -s tool/ios -p "test_*.py"
```

Flutter 能在 Windows 上按 iOS 目标编译 Dart 内核和资源。组件测试覆盖 iPhone 和 iPad 尺寸、安全区、键盘、侧栏、多选、消息可见性和拒绝权限路径。Swift 编译器的 `-parse` 只检查语法。没有 Apple SDK 时，这些检查均不包含 UIKit、AVFoundation 和 Flutter iOS 嵌入层的联编，也不会产出 IPA。

## 第一次真机验收

- 将 iPhone 与 Windows 电脑连到同一局域网。在同频中扫码，核对电脑端请求并确认。拒绝相机权限后可手动输入电脑的 IPv4 地址，再核对两端六位数。iOS 采用直连，当前不发送 UDP 发现广播，不需要蓝牙。
- 第一次访问局域网时允许系统授权。如果连接被拒，可在系统设置中打开同频的本地网络权限再重试。电脑切换 IP 后，可从设备选项重新输入地址。
- 首次连通后选择是否允许通知。验证当前会话静音、普通摘要、点通知回到会话，以及返回前台自动重连。iOS 挂起应用后无法保证实时传输。大文件传输期间请保持应用在前台。
- 分别验证竖拍视频、照片和文档的暂存、移除、整批发送、接收、预览及另存。试一次退到后台、恢复播放、断网后重连。
- 录屏或镜像开启时尝试查看阅后消息，确认没有开始倒计时。停止录屏后再打开，核对倒计时和双方销毁。iOS 无法阻止普通截图或另一台设备拍摄。
- 在保留签名身份和应用标识的前提下覆盖安装，核对历史、草稿、附件和设备配对。勿用卸载重装代替覆盖升级。

可查阅 [Flutter 的 iOS 构建说明](https://docs.flutter.dev/deployment/ios)、[Codemagic 的 Flutter 配置](https://docs.codemagic.io/yaml-quick-start/building-a-flutter-app/) 和 [Apple 局域网权限说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。
