# 同频 · AirSub

用同频在局域网里私聊、建群，互传文字、链接、照片、视频和文件。Windows、Android 和 iOS 设备可以任意组合。成员之间直接连接，无需注册账号或部署中转服务。

[使用指南](docs/USAGE.md) · [开发文档](docs/DEVELOPMENT.md) · [iOS 构建](docs/IOS.md) · [数据与隐私](docs/PRIVACY.md)

<p align="center">
  <a href="docs/images/windows-chat.png"><img src="docs/images/windows-chat.png" width="74%" alt="Windows 浅色模式，侧栏设备列表与聊天中的文件卡片"></a>
  <a href="docs/images/android-chat.png"><img src="docs/images/android-chat.png" width="24.4%" alt="Android 深色模式下的同一段会话与悬浮底栏"></a>
</p>

Windows 浅色与 Android 深色预览使用同一段示例会话。点击图片可查看原图。

## 平台支持

| 平台 | 支持情况 |
| --- | --- |
| Windows | 提供 x64 和 ARM64 单文件 EXE，自动清理旧运行缓存。支持自动选择局域网地址、系统通知和轻量托盘 |
| Android | 首次使用可逐项授权。支持扫码、附近发现、手动配对和可选后台常驻。提供 ARMv7、ARM64 和通用 APK，均使用测试签名 |
| iOS | 面向 iOS 15 及以上的 iPhone 和 iPad。支持 Bonjour 附近发现、扫码和手动配对，真机安装需签名 |

本仓库保存源码、资源和构建脚本。正式版按版本和平台归档到 `dist/Release/v<版本号>/<平台>/`，校验清单位于版本目录。测试版四个安装包直接放入 `dist/Debug/`。参阅[构建、打包与校验](docs/DEVELOPMENT.md#统一整理和校验安装包)。

Windows ARM64 可在 [GitHub Actions](https://github.com/shawude/AirSub/actions/workflows/windows-arm64.yml) 手动构建。iOS 可在 [GitHub Actions](https://github.com/shawude/AirSub/actions/workflows/ios-unsigned.yml) 手动构建未签名 IPA，产物保留 1 天。已验证的版本可勾选 `quick_build` 快速打包。详见[iOS 构建与签名](docs/IOS.md)。

## 第一次互传

1. 两台设备接入同一局域网，打开同频的「连接设备」页。Android 和 iOS 都提供两步权限引导。连接需要局域网访问，相机和通知可按需开启。
2. 在任意一端点「附近设备」中的对方，或手动输入对方的 IPv4 地址。核对两端的六个表情和顺序后分别确认。手机也可以扫码，电脑直接显示二维码，手机上点「我的二维码」即可展示，由展示码的一端确认。
3. 选择设备，输入文字或添加附件。检查输入框上方的暂存内容，点「发送」。

## 常用功能

- **[局域网群聊](docs/USAGE.md#局域网群聊)**　点「更多 → 发起群聊」，选择至少两台已配对设备。成员自动入群，彼此无需单独配对。群主离线后，已入群的其他成员仍能互发消息和文件。
- **多设备会话**　私聊和群聊的记录、未读数、草稿和发送队列彼此独立。点群消息的发送状态，可查看各成员的送达和已读情况。
- **批量传输**　发送前可预览图片和视频、移除单个附件。同批至少三张照片时可合并展示，普通大文件支持断点续传。
- **消息管理**　支持搜索、回复、批量选择、收藏和本机删除。私聊还可为双方删除。应用内剪贴板汇总当前会话的普通文字和链接。
- **私聊阅后即焚**　支持文字、图片和视频。接收人点开后才开始倒计时，可设 5～60 秒，支持提前销毁。
- **本机存储**　聊天记录加密保存。可按周期清空本机数据，同时保留配对、昵称和头像。
- **[版本更新](docs/USAGE.md#版本更新)**　在「设置 → 版本更新」手动检查或开启自动更新。默认关闭。开启后通过 GitHub Releases 检查正式版，每天最多提醒一次，点「立即更新」才下载。
- **系统日志**　在「设置 → 帮助与反馈」可直接[导出日志压缩包](docs/USAGE.md#导出系统日志)，也可清空本机运行记录。同频不会自动上传日志。

> 普通附件和续传文件保留原始格式。卸载、清除数据或更换签名身份前，请先另存重要文件。详见[存储和删除范围](docs/PRIVACY.md)。

## 开发起点

使用 Flutter 3.50.4 和 Dart 3.14.4。在项目根目录执行以下检查。

```sh
python -B tool/prepare_emoji.py
flutter pub get
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
```

应用入口在 [lib/main.dart](lib/main.dart)，轻量托盘入口在 [lib/standby.dart](lib/standby.dart)。平台依赖和分模块测试见[开发文档](docs/DEVELOPMENT.md)。修改代码时可参考[提交规范](CONTRIBUTING.md)。

## 第三方组件与设计参考

三端统一使用 Apple Emoji 风格，普通消息仍传输 Unicode 原文。iOS 使用系统自带的 Apple 表情。Windows、Android 和配对图案使用 [emoji-data 的 Apple 图稿](https://github.com/iamcal/emoji-data#image-sets)。图稿版权归 Apple Inc. 所有。Apple 对跨平台使用与内嵌有明确限制，详见[资源规范和授权说明](docs/DEVELOPMENT.md#emoji-规范)。

Android 扫码使用 [ZXing Core](android/app/src/main/assets/licenses/zxing-core.txt)。悬浮底栏的交互参考 [KernelSU Manager](https://github.com/tiann/KernelSU)，由 Flutter 组件和[片段着色器](shaders/glass.frag)实现。
