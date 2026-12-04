# SilBar

一款轻量级 macOS 菜单栏系统监控工具，实时显示系统状态信息。

![SilBar 界面](screenshot.png)

## 功能特性

- **网速监控** - 实时显示上传/下载速度
- **CPU 监控** - CPU 占用率和温度
- **内存监控** - 内存使用百分比
- **存储监控** - 磁盘空间使用情况
- **网络图表** - 网络流量可视化
- **剪贴板历史** - 在状态栏快速访问并复制最近 20 条文本
- **进程列表** - 显示网络和内存占用最高的进程

## 系统要求

- macOS 26+
- Swift 6.2+

## 安装

### 从源码构建

```bash
git clone https://github.com/silfoxs/silbar.git
cd silbar
swift build -c release
```

构建产物位于 `.build/release/SilBar`

### 构建 App Bundle

```bash
./script/build_and_run.sh package
```

正式发布以 `build.env` 为版本来源。

```env
APP_VERSION=0.3.10
APP_BUILD_NUMBER=1
```

如果不在 `build.env` 中指定 `APP_VERSION`，脚本会从最新的 `Silbar-v*` tag 推导版本，例如 `Silbar-v0.2.0` 会生成 app 版本 `0.2.0`。如果两者都未设置，构建将退出并提示错误。

也可以在构建时临时覆盖：

```bash
APP_VERSION=1.2.3 APP_BUILD_NUMBER=42 ./script/build_and_run.sh package
```

### 应用内更新

设置页底部提供“检查更新”。SilBar 从 GitHub Release 选择与当前运行架构匹配的 DMG，验证 SHA‑256、应用标识、版本和代码签名。新版启动并完成初始化后才删除旧版。新版启动失败时尝试恢复旧版，安装目录不可写时提供手动下载入口。这套回滚流程从使用新版更新器发起的更新开始生效。

公开构建使用 ad-hoc 签名，SHA‑256 和签名校验用于检查安装包完整性。macOS 首次打开从互联网下载的应用时可能显示安全提示，提示内容取决于系统版本和设置。Release 资产需要提供有效的 GitHub SHA‑256 摘要，客户端才能安装更新。

### 发布 DMG

1. 在 `build.env` 更新版本号并合入 `main`。
2. 推送 `main` 会自动运行 **Test and package SilBar**。对于尚未发布的版本，测试通过后工作流会构建 `arm64` DMG，校验版本、签名和应用启动，再上传到 GitHub Release 草稿。
3. 在 GitHub Releases 中打开草稿，确认后手动点击 **Publish release** 公开发布。

如果版本标签已指向 `main` 中的提交，工作流会从该标签构建。也可以在 Actions 页面从 `main` 手动运行工作流。

客户端也识别 `x86_64` 和 `universal` DMG。当前发布流程只构建 Apple Silicon 安装包。

## 使用

运行 SilBar 后，它会出现在菜单栏中。点击图标即可查看系统状态面板。

### 状态栏显示项

可在设置中自定义显示：
- 网络上传下载量
- CPU 占用
- CPU 温度
- 内存占用
- 硬盘占用

### 剪贴板历史

历史只保存在内存中，最多保留 20 条文本，每条最多 256 KiB。带有受支持的敏感或临时标记的内容会被跳过。可以从面板暂停或清空历史，关闭设置中的“剪贴板历史”会停止采集。

## 项目结构

```
Sources/SilBar/
├── App/              # 应用入口
├── Models/           # 数据模型
├── Services/         # 系统数据采样服务
├── Stores/           # 状态管理
├── Support/          # 辅助工具类
└── Views/            # UI 视图
```

## 技术栈

- SwiftUI
- AppKit
- IOKit (CPU 温度读取)

## 许可证

MIT License
