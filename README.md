# PocketCore

Android 代理客户端实验版，侧重节点导入、原生配置编辑和日志查看。界面和 Android 插件基于 [v2ray_box](https://github.com/pesaregorg/v2ray_box) 的 MIT 授权代码，插件基线为 `bc194f6a2fddee401d1c3b8141fec8d76c8d19f3`。本仓库包含对插件 sing-box 日志转发的修改。

## 当前功能

- 从剪贴板、手动输入或二维码导入节点链接，以及 HTTP(S) 地址提供的纯文本或 Base64 节点列表。导入前显示数量。
- 在设置页手动切换 Xray 和 sing-box，选取节点进行连接或延迟测试。
- 查看、编辑和校验生成的内核 JSON，并使用编辑后的 JSON 发起连接。
- 查看、搜索、复制和清空日志。sing-box 进程输出和服务日志已接入。
- 界面支持简体中文和英文，可跟随系统语言或在设置中切换。

订阅 URL 目前不保存或自动更新，JSON 修改不会持久保存。Xray 完整内核输出尚未接入。内核日志和内核返回的原始错误可能使用英文。该版本尚未在真实 Android 设备和真实节点上验证，复制日志前应检查其中的敏感信息。

## Android 构建

已验证的构建环境为 Windows、Flutter 3.38.9、Java 17、Android SDK 36 和 NDK 28.2.13676358。目标架构为 `arm64-v8a`，最低 Android 7.0（API 24）。

在仓库根目录的 PowerShell 中运行：

```powershell
.\scripts\setup-cores.ps1
cd PocketCore
flutter pub get
flutter build apk --debug --target-platform android-arm64
```

脚本下载内核并核对 SHA-256。libXray 使用 Maven Central 上第三方发布的 `io.github.toolshubofficial:libxray:26.6.1`，其源代码和构建过程尚未独立核实。sing-box 使用官方 v1.12.22 的 Android arm64 发布包。APK 是调试构建，运行效果取决于设备和配置。

## 第三方组件和许可

本仓库中的 `v2ray_box` 和基于其示例的界面按照 MIT 协议提供，原作者版权声明见 [LICENSE](LICENSE) 及 [v2ray_box/LICENSE](v2ray_box/LICENSE)。

运行时依赖 [Xray-core](https://github.com/XTLS/Xray-core)（MPL-2.0）、[libXray](https://github.com/XTLS/libXray)（MIT）及 [sing-box](https://github.com/SagerNet/sing-box/tree/v1.12.22)（GPL-3.0 或更高版本）。使用或分发二进制文件时，还应遵循所含组件的许可条款。
