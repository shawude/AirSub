# iOS 构建、签名与验收

[项目首页](../README.md) · [开发与构建](DEVELOPMENT.md) · [数据与隐私](PRIVACY.md)

同频使用 Flutter 3.50.4，iPhone 和 iPad 最低支持 iOS 15。工程入口在 [Runner.xcworkspace](../ios/Runner.xcworkspace)，云端工作流在 [codemagic.yaml](../codemagic.yaml)。签名证书、私钥和描述文件留在自己的签名环境中。

## 在 Windows 上启动云端构建

**本机不需要安装 Xcode。** 使用浏览器操作 Codemagic，由云端 Mac 编译应用。工作流只生成未签名包，不读取或上传个人签名材料。

1. 在 [Codemagic](https://codemagic.io/) 进入 **Applications → Add application**，选 GitHub。授权时只选择需要构建的私有仓库 [shawude/AirSub](https://github.com/shawude/AirSub)。首次连接可参考[添加 GitHub 应用](https://docs.codemagic.io/partials/github/)。
2. 选择 Flutter 项目，使用仓库根目录的 [codemagic.yaml](../codemagic.yaml)。在 **Start new build** 中选择 `main` 分支和 `ios-unsigned` 工作流。没有设置推送触发、定时触发或自动发布。
3. 核对应用标识。默认值为 `dev.airsub.airsub`。如果描述文件使用其他标识，在构建环境中设置 `IOS_BUNDLE_ID`，例如 `com.example.airsub`。这里只填写标识字符串。
4. 手动开始构建。成功后在构建产物中下载 `AirSub-iOS-unsigned.ipa` 和 `AirSub-iOS-unsigned.ipa.sha256`，同时检查两张模拟器截图和测试日志。
5. 在本地核对摘要后，用自己的签名工具对内嵌框架和应用签名，再安装到匹配描述文件的设备。未签名 IPA 无法直接安装。覆盖安装时应保持相同的应用标识、签名团队和钥匙串访问组。

Windows 可用以下命令计算下载文件的摘要，与随包的校验文件比对。

```powershell
Get-FileHash -LiteralPath .\AirSub-iOS-unsigned.ipa -Algorithm SHA256
Get-Content -LiteralPath .\AirSub-iOS-unsigned.ipa.sha256
```

## 云端验证与产物

| 环节 | 实际操作 | 输出或判定 |
| --- | --- | --- |
| Flutter | 解析依赖，静态分析，运行单元、组件与回环通信测试 | 失败时停止 |
| 原生代码 | 新建临时 iPhone 模拟器，编译 Debug 工程，执行 RunnerTests | `RunnerTests.log` 包括钥匙串、私密文件边界和媒体命名测试 |
| 冷启动 | 重装模拟器应用，检查进程、密钥文件和历史库初始化 | 保存 `iPhone-light.png` 和 `iPhone-dark.png`，供人工核对 |
| 真机目标 | 执行 `flutter build ios --release --no-codesign --no-pub` | 输出 `build/ios/iphoneos/Runner.app` |
| 打包 | 检查 iPhoneOS、ARM64、主程序、资源、内嵌框架、执行权限和签名材料 | 生成 `build/airsub-ios/AirSub-iOS-unsigned.ipa` 及 SHA-256 |

[构建脚本](../tool/ios/build_unsigned.sh)只删除本次创建的临时模拟器。运行日志和截图可帮助排查故障。截图需要人工核对布局。拿到 IPA 后，仍需签名安装和局域网真机验收。

### 构建失败时

| 现象 | 检查位置 |
| --- | --- |
| 看不到 `ios-unsigned` | 核对授权的仓库、分支和根目录的 `codemagic.yaml`，确保使用 YAML 配置 |
| 找不到可用的模拟器 | 检查 macOS 构建机的 Xcode 和 iOS Simulator 运行时 |
| 原生测试或冷启动失败 | 先查看构建日志中的首条错误、`RunnerTests.log` 及已生成的截图。确认相机、局域网权限说明和 Keychain 初始化 |
| 已编译但没拿到 IPA | 检查真机目标构建与[打包校验](../tool/ios/apple_build.py)。模拟器应用不能打包为真机 IPA |
| 签名后不能安装或覆盖 | 核对描述文件、设备、应用标识与签名身份。重要文件未另存前不要卸载旧版 |

## 在 Mac 上运行同一流程

安装 Xcode、iOS 模拟器运行时和对应 Flutter SDK 后，从仓库根目录运行。

```bash
IOS_BUNDLE_ID=com.example.airsub bash tool/ios/build_unsigned.sh
```

在 Xcode 手工调试时，可在忽略提交的 `ios/Flutter/Local.xcconfig` 写入 `AIRSUB_BUNDLE_ID = com.example.airsub`。云端脚本仅在指定 `IOS_BUNDLE_ID` 时临时覆盖该值。

## Windows 本地检查

```powershell
flutter pub get
flutter analyze
flutter test --no-pub --concurrency=1
flutter build bundle --target-platform=ios --release --no-pub
python -B -m unittest discover -s tool/ios -p "test_*.py"
```

Flutter 能在 Windows 上按 iOS 目标编译 Dart 内核和资源。组件测试覆盖 iPhone 和 iPad 尺寸、安全区、键盘、侧栏、多选、消息可见性和拒绝权限路径。Swift 编译器的 `-parse` 只检查语法。没有 Apple SDK 时，这些检查均不包含 UIKit、AVFoundation 和 Flutter iOS 嵌入层的联编，也不会产出 IPA。

## 真机验收清单

- 将 iPhone 与 Windows 电脑连到同一局域网。在同频中扫码，核对电脑端请求并确认。拒绝相机权限后可手动输入电脑的 IPv4 地址，再核对两端六位数。iOS 采用直连，不发送 UDP 发现广播，无需蓝牙。
- 第一次访问局域网时允许系统授权。如果连接被拒，可在系统设置中打开同频的本地网络权限再重试。电脑切换 IP 后，可从设备选项重新输入地址。
- 首次连通后选择是否允许通知。验证当前会话静音、普通摘要、点通知回到会话，以及返回前台自动重连。iOS 挂起应用后无法保证实时传输。大文件传输期间请保持应用在前台。
- 分别验证竖拍视频、照片和文档的暂存、移除、整批发送、接收、预览及另存。试一次退到后台、恢复播放、断网后重连。
- 录屏或镜像开启时尝试查看阅后消息，确认没有开始倒计时。停止录屏后再打开，核对倒计时和双方销毁。iOS 无法阻止普通截图或另一台设备拍摄。
- 在保留签名身份和应用标识的前提下覆盖安装，核对历史、草稿、附件和设备配对。勿用卸载重装代替覆盖升级。

可查阅 [Flutter 的 iOS 构建说明](https://docs.flutter.dev/deployment/ios)、[Codemagic 的 Flutter 配置](https://docs.codemagic.io/yaml-quick-start/building-a-flutter-app/) 和 [Apple 局域网权限说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。
