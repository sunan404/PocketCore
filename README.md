# PocketCore

Android 代理客户端实验版，侧重节点导入、原生配置编辑和日志查看。界面和 Android 插件基于 [v2ray_box](https://github.com/pesaregorg/v2ray_box) 的 MIT 授权代码，插件基线为 `bc194f6a2fddee401d1c3b8141fec8d76c8d19f3`。本仓库对 Android 插件的配置生成、权限处理和日志转发做了修改。

## 当前功能

- 支持剪贴板、手动输入、扫码导入节点，以及 HTTP(S) 订阅提供的纯文本或 Base64 链接列表。导入预览显示新增、移除和跳过数量。
- 支持为订阅命名、按来源筛选、手动更新和删除。按完整链接去重，保留手动导入和多个订阅共用的节点。下载失败或没有可用节点时保留原列表。
- 支持按名称、服务器或协议搜索，单独或批量测试延迟，按延迟排序。延迟测试和分享使用原始节点链接。
- 可设置首选内核 Xray 或 sing-box。部分 Xray 不兼容的链接会自动使用 sing-box。首页和编辑器显示所用内核。
- JSON 编辑器支持格式化、结构检查、临时连接、保存和重置。自定义配置依照完整节点链接、实际内核和连接模式分别保存，下一次连接生效。重置后重新生成。sing-box 需保留 127.0.0.1:10808 的 mixed 入站。
- 支持搜索日志、按错误或警告等等级筛选、复制当前结果和清空。开启调试模式会提高新生成的 sing-box 配置的日志级别。已保存的自定义配置沿用自己的日志设置。
- 界面支持简体中文和英文，可跟随系统或手动切换。

## 升级与使用

从 1.0.1 覆盖安装后，已有节点按手动节点保留。旧版没有保存订阅地址，需要重新导入一次地址才能更新。点击首页右上角的加号导入，点击订阅旁的同步按钮更新。更新时请检查移除数量，链接发生变化会视为新节点。确认移除独有节点后，其自定义配置也会删除。新版保存格式发生变化，旧版无法读取新版保存的节点库。

订阅地址、节点凭据和 JSON 会保存在设备上，未额外加密。建议优先使用 HTTPS。复制日志时会遮盖常见链接、UUID 和部分凭据字段，仍可能包含域名、IP 或其他敏感信息，分享前请检查。

目前需要手动更新订阅。JSON 结构检查无法替代实际运行，Xray 完整内核输出尚未接入。部分原始日志或错误为英文。当前版本尚未在真实 Android 设备和真实节点上验证。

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
