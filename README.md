# 同频 · AirSub

Windows 和 Android 之间的个人局域网聊天与文件互传工具。目前支持一台电脑配对一部手机。两端直接连接，不要求账号或公网服务器。

## 使用

1. 完整解压 Windows 压缩包，保留同目录的 DLL 和 `data` 文件夹，运行 `airsub.exe`。Windows 窗口默认外框为 1460 × 900 像素，遇到较小的屏幕时会按工作区收小。
2. 在 Android 上安装 APK。将手机和电脑接入同一局域网，打开同频。
3. 在手机上选择附近的电脑，也可手动输入电脑端显示的 IPv4 地址。确认两端配对码一致后，分别点击确认。
4. 发送文字、图片或文件。电脑支持拖放。安卓可以从其他应用的系统分享菜单选择同频，确认后发送。文件保存在本机，发送方收到对方的接收确认后显示已发送。
5. Windows 点关闭按钮会驻留系统托盘。单击托盘图标恢复窗口，通过托盘右键菜单或应用内更多菜单退出。消息提醒使用系统通知，是否展示由系统通知设置决定。

如果设备列表为空，先检查两个设备能否互相访问。访客 Wi-Fi 的客户端隔离或防火墙可能阻止连接。服务使用 UDP 47871 发现电脑，TCP 47871 建立 TLS 连接。建议仅在可信的专用网络使用。重置设备后需要在两边解除配对，再核对新配对码。

## 操作与外观

- Windows 默认使用同频的自定义标题栏。拖动顶端空白处移动窗口，双击可最大化或还原。要恢复系统样式，在「设置」里关闭「自定义标题栏」并保存。切换后立即生效，下次打开继续沿用。
- Windows 可用 `Ctrl+K` 或 `Ctrl+F` 搜索，`Ctrl+B` 收起侧栏。默认 Enter 发送、Shift+Enter 换行，可在设置改为 Ctrl+Enter 发送。
- 点击主题按钮在跟随系统、月之亮面、月之暗面之间切换。会保留上次选择，并响应系统减少动画偏好。
- 点击耳机少女打开「其他」菜单，可发送图片或文件、切换主题、查看设备连接或打开设置。Windows 也支持右键点击插画。
- 安卓端默认开启悬浮底栏、背景模糊、液态玻璃和动态高光。点击切页，横向拖动可以移动指示器。支持 Impeller 着色器过滤的设备启用实时折射，其他设备使用模糊和边缘高光。动态反光需要设备传感器。
- 悬浮底栏参考 [KernelSU Manager](https://github.com/tiann/KernelSU/blob/main/manager/app/src/main/java/me/weishu/kernelsu/ui/component/FloatingBottomBar.kt) 的交互表现，使用 Flutter 绘制和独立的片段着色器实现。

## 本地数据和限制

Windows 的应用数据在 `%LOCALAPPDATA%\AirSub`，接收目录为系统「下载」下的 `AirSub` 文件夹。Android 使用应用私有目录，重要文件请先点另存为，再卸载或清除应用数据。删除消息会移除本机记录，保留接收文件。剪贴板页面列出本应用互传的文字，不会持续读取系统剪贴板。

配对记录、设备身份和消息库保存在本机。请勿公开应用数据目录。历史记录没有额外的数据库加密。已配对设备可进入发送队列，重连后补发。Windows 待发文件须保留在原路径。传输中断时重传整个文件。Android 在后台可能被系统暂停，请打开两端完成收发。

## 开发

本次使用 Flutter 3.50.4 和 Dart 3.14.4。Windows 需要 Visual Studio 的 C++ 桌面开发工具。Android 需要 Android SDK、JDK 和与 Flutter 工具链匹配的 Gradle、NDK。常规开发命令如下。

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d windows
flutter build windows --release
flutter build apk --release
```

本次本机测试包使用 Flutter AOT 构建 Android 资源与各 ABI，使用 Android SDK 工具和 Kotlin 编译原生壳并用本地调试证书签名。项目模板中的 release 也暂用调试签名。对外发布前需另行配置正式签名，并将密钥和密码保留在仓库外。

## 目录

| 路径 | 用途 |
| --- | --- |
| `lib/src/network` | 发现、配对、会话、流式传输 |
| `lib/src/data` | 应用私有嵌入式数据库、系统通道 |
| `lib/src/controller.dart` | 离线队列、消息状态与设置 |
| `lib/src/ui` | Windows 和 Android 自适应界面 |
| `assets`、`shaders` | 插画、头像和玻璃着色器 |
| `windows/runner` | 窗口、托盘、通知、拖放和文件对话框 |
| `android/app/src/main` | 文件访问、系统分享、通知、倾斜传感器 |
| `test` | 回环通信、离线队列、窗口与触控测试 |

保留 `pubspec.lock`。构建产物、编辑器文件、设备数据和签名材料不进仓库。提交采用 Conventional Commits。
