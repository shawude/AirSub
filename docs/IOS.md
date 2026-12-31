# iOS 构建、签名与验收

[项目首页](../README.md) · [开发与构建](DEVELOPMENT.md) · [数据与隐私](PRIVACY.md)

同频使用 Flutter 3.50.4，最低支持 iOS 15。Windows 用户可在浏览器中启动云端 Mac 构建。GitHub Actions 和 Codemagic 共用[构建脚本](../tool/ios/build_unsigned.sh)，不要求把签名证书、私钥或描述文件交给构建平台。

## 选完整验证还是快速打包

| 用途 | GitHub Actions | Codemagic | 本地 Mac |
| --- | --- | --- | --- |
| 修改了客户端、依赖或原生权限，需要完整验证 | 默认，保持 `quick_build` 关闭 | `ios-unsigned` | `bash tool/ios/build_unsigned.sh` |
| 已验证同一版客户端，只需再次导出 IPA | 勾选 `quick_build` | `ios-quick` | `bash tool/ios/build_unsigned.sh quick` |

快速打包省去静态分析、Flutter 回归和模拟器启动，仍会执行打包工具测试、权限清单检查和真机编译，并核对应用标识、ARM64、执行权限与 SHA-256。它缩短分到机器后的工作时间，无法保证排队时长。快速打包成功不代表这一轮运行了模拟器测试。

## 直接在 GitHub 编译

1. 打开 [Actions → iOS · 未签名 IPA](https://github.com/shawude/AirSub/actions/workflows/ios-unsigned.yml)，点击 **Run workflow**，选择 `main`。需要有仓库写入权限。
2. 根据上表选择是否勾选 `quick_build`。默认使用 Apple Silicon Mac。若排队超时，可勾选 `use_intel` 改用标准 Intel Mac，输出仍为 ARM64 真机包。
3. 应用标识 `bundle_id` 可留空，默认使用 `dev.airsub.airsub`。如果描述文件要求另一个标识，只填对应的字符串，例如 `com.example.airsub`。
4. 点击 **Run workflow** 确认。在新运行的详情页查看当前执行步骤。
5. 成功后，在运行摘要的 **Artifacts** 中下载 `AirSub-iOS-unsigned`，解压得到 `AirSub-iOS-unsigned.ipa` 和 `AirSub-iOS-unsigned.ipa.sha256`。下载需登录 GitHub。

[GitHub 工作流](../.github/workflows/ios-unsigned.yml)仅手动触发，使用标准 macOS 构建机。推送代码不会启动构建，不会发布 GitHub Release。只上传上述两个文件，**产物保留 1 天**。到期前请下载到本地。

> 公开仓库中，登录 GitHub 且有读取权限的用户可以[下载构建产物](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/download-workflow-artifacts)。不要在输入框中填写密钥或个人信息。一天的期限仅适用于这份产物，运行日志和别人保存的副本另行管理。

## 使用 Codemagic

当 GitHub 的 Mac 排队较长时，也可以切换到另一家构建平台。两边独立分配机器，通常只需选一个平台运行。

1. 打开 [Codemagic Applications](https://codemagic.io/apps)，点击 **Add application**。
2. 公开仓库可选 **HTTPS/SSH**，填 `https://github.com/shawude/AirSub.git` 并选择 **Public repository**。私有仓库可通过 GitHub 应用接入，只授权所需仓库，详见[官方接入说明](https://docs.codemagic.io/getting-started/adding-apps/)。
3. 选择 Flutter 项目，使用根目录的 [codemagic.yaml](../codemagic.yaml)。如需覆盖应用标识，设置 `IOS_BUNDLE_ID` 环境变量。
4. 在 **Start new build** 中选择 `main` 分支，再选 `ios-quick` 或 `ios-unsigned`。完成后下载 IPA 和校验文件。只有完整流程会生成并在 Codemagic 保留测试日志和模拟器截图。GitHub 的 1 天保留设置不适用于其他平台。

## 在 Windows 校验并自行签名

将 IPA 和校验文件放在同一目录，在此目录中打开 PowerShell。

```powershell
$expected = ((Get-Content -LiteralPath .\AirSub-iOS-unsigned.ipa.sha256 -Raw) -split '\s+')[0]
$actual = (Get-FileHash -LiteralPath .\AirSub-iOS-unsigned.ipa -Algorithm SHA256).Hash
if ($actual -ne $expected) { throw 'IPA SHA-256 不匹配，请重新下载并检查来源' }
Write-Output 'IPA 校验通过'
```

确认来源和摘要后，用自己的签名工具为内嵌框架和应用签名，再安装到匹配描述文件的设备。未签名 IPA 无法直接安装。覆盖安装时应保持相同的应用标识、签名团队和钥匙串访问组。

## 完整验证与产物

| 环节 | 实际操作 | 输出或判定 |
| --- | --- | --- |
| Flutter | 解析依赖，静态分析，运行单元、组件与回环通信测试 | 失败时停止 |
| 原生代码 | 新建临时 iPhone 模拟器，编译 Debug 工程，执行 RunnerTests | `RunnerTests.log` 包括钥匙串、私密文件边界和媒体命名测试 |
| 冷启动 | 重装模拟器应用，检查进程、密钥文件、历史库初始化以及数字和 Emoji 实际渲染 | 检查明暗主题中各数字、符号和彩色表情的像素。另生成 `iPhone-light.png` 和 `iPhone-dark.png`，仅 Codemagic 保留截图 |
| 真机目标 | 执行 `flutter build ios --release --no-codesign --no-pub` | 输出 `build/ios/iphoneos/Runner.app` |
| 打包 | 检查 iPhoneOS、ARM64、主程序、资源、内嵌框架、执行权限和签名材料 | 生成 `build/airsub-ios/AirSub-iOS-unsigned.ipa` 及 SHA-256 |

[构建脚本](../tool/ios/build_unsigned.sh)只删除本次创建的临时模拟器。运行日志和截图可帮助排查故障。GitHub 上可直接查看步骤日志，截图与单独的日志文件只在 Codemagic 构建中发布。拿到 IPA 后，仍需签名安装和局域网真机验收。

### 构建失败时

| 现象 | 检查位置 |
| --- | --- |
| GitHub 上没有 **Run workflow** | 打开对应工作流页面，确认 Actions 已启用、默认分支含工作流文件且账号有写入权限 |
| 修复已推送，任务仍报同一个错误 | [重新运行旧任务](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)会使用原提交。要使用修复后的代码，请在工作流首页选择 `main` 并点 **Run workflow**，核对新记录的提交号 |
| 任务排队后取消，提示 `The job was not acquired` | 构建机没有接到任务。确认旧任务已经结束，再从 **Run workflow** 切换 `use_intel` 重试，无需改签名信息 |
| GitHub 下载项已过期 | 再次手动构建，并在 1 天内下载 |
| Codemagic 看不到 `ios-quick` 或 `ios-unsigned` | 核对授权的仓库、分支和根目录的 `codemagic.yaml`，确保使用 YAML 配置 |
| 找不到可用的模拟器 | 检查 macOS 构建机的 Xcode 和 iOS Simulator 运行时 |
| 原生测试或冷启动失败 | 先查看运行日志中的首条错误。确认相机、局域网权限说明和 Keychain 初始化 |
| 已编译但没拿到 IPA | 检查真机目标构建与[打包校验](../tool/ios/apple_build.py)。模拟器应用不能打包为真机 IPA |
| 签名后不能安装或覆盖 | 核对描述文件、设备、应用标识与签名身份。重要文件未另存前不要卸载旧版 |

## 在 Mac 上运行同一流程

安装 Xcode、iOS 模拟器运行时和对应 Flutter SDK 后，从仓库根目录运行。

```bash
IOS_BUNDLE_ID=com.example.airsub bash tool/ios/build_unsigned.sh
```

使用 [Runner.xcworkspace](../ios/Runner.xcworkspace) 在 Xcode 手工调试时，可在忽略提交的 `ios/Flutter/Local.xcconfig` 写入 `AIRSUB_BUNDLE_ID = com.example.airsub`。云端脚本仅在指定 `IOS_BUNDLE_ID` 时临时覆盖该值。如果本地覆盖了默认标识，运行快速模式时也请传入相同的 `IOS_BUNDLE_ID`。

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

- 首次运行查看「连接设备」与「接收消息」两步引导。分别测试跳过和完成，重启时不应重复展示。打开「设置 → 通知 → 权限引导」，确认能重新进入并从系统设置返回刷新授权状态。
- 分别让 iPhone 与 Android、另一台 iOS 设备和 Windows 电脑连接同一局域网。验证 Bonjour 查找、双向列表配对、展示二维码、扫码、手动输入和重启重连。手动与列表配对需核对六个表情，扫码由出示方确认。
- iOS 使用系统 Bonjour 浏览 `_airsub._tcp`，通过 UDP 单播交换设备信息，无需蓝牙。跳过引导后，点「附近设备」旁的「查找」启动搜索。若网络过滤 Bonjour，仍应能通过扫码或地址连接。
- 在真机上点「本地网络 → 请求」，验证允许、拒绝、没有可用网络和返回设置恢复。iOS 没有通用的本地网络权限查询，模拟器也无法验证该授权流程。若没有立即出现提示，请在实际连接时核对。已配对设备离线后可从设备选项检查权限或重新输入地址。
- 分别测试开启和跳过通知授权。跳过后配对不应再自动弹出通知请求。验证当前会话静音、普通摘要、点通知回到会话，以及返回前台自动重连。iOS 挂起应用后无法保证实时传输。大文件传输期间请保持应用在前台。
- 分别验证竖拍视频、照片和文档的暂存、移除、整批发送、接收、预览及另存。试一次退到后台、恢复播放、断网后重连。
- 录屏或镜像开启时尝试查看阅后消息，确认没有开始倒计时。停止录屏后再打开，核对倒计时和双方销毁。iOS 无法阻止普通截图或另一台设备拍摄。
- 在保留签名身份和应用标识的前提下覆盖安装，核对历史、草稿、附件和设备配对。勿用卸载重装代替覆盖升级。

可查阅 [Flutter 的 iOS 构建说明](https://docs.flutter.dev/deployment/ios)、[Codemagic 的 Flutter 配置](https://docs.codemagic.io/yaml-quick-start/building-a-flutter-app/) 和 [Apple 局域网权限说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。
