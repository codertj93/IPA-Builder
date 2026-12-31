<div align="center">

<img src="docs/assets/logo.png" width="96" height="96" alt="IPA Builder Logo" />

# IPA Builder

**面向 iOS 开发者的原生 macOS 打包与分发工具**

支持原生 iOS、Flutter 和 React Native 工程，可一键打包并分发 IPA。<br/>
内置 Git 管理、签名检查、IPA 体检与重签名、真机调试和网络抓包工具。

**[下载最新版 IPA Builder v1.9.0（macOS DMG）](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.dmg)**

macOS 14 或更高版本 · 支持 Apple Silicon 和 Intel

[下载 ZIP](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.zip) · [SHA-256 校验值](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/SHA256SUMS.txt) · [最新发布页](https://github.com/codertj93/IPA-Builder/releases/latest)

[快速开始](#快速开始) · [更新日志](#更新日志) · [产品演示](#产品演示) · [界面预览](#界面预览) · [开发者工具](#开发者工具)

</div>

## 快速开始

> 安装包未经 Apple 公证。打开前请确认来源。若 DMG 保存在默认下载目录，可在终端运行 `shasum -a 256 ~/Downloads/IPABuilder-v1.9.0-macOS.dmg`，与上方校验文件中对应的值比对。

1. **安装应用**　打开 DMG 或解压 ZIP，将 IPA Builder 拖入「应用程序」。
2. **导入工程**　打包需要 Xcode。启动 IPA Builder，导入原生 iOS、Flutter 或 React Native 工程。
3. **导出 IPA**　在打包向导中选择构建方案和导出方式，检查签名后开始打包。需要自动分发时，再配置目标平台和凭据。

## 更新日志

**[v1.9.0（Build 19）](docs/release-notes/v1.9.0.md)**

- **启动与升级**　保留已有工程、队列和凭据，升级后直接进入工作台，无需确认迁移弹窗。
- **自动分发**　恢复图形界面和命令行的自动交付流程，打包成功后可按配置分发 IPA、上传 dSYM 并发送通知。
- **Git 工作台**　按 `⌘2` 查看代码差异、按代码块暂存修改，或从选定的提交区间生成更新说明并填入打包页。

[查看所有发布记录](https://github.com/codertj93/IPA-Builder/releases)

## 常用功能

| 任务 | 可以完成的操作 |
| --- | --- |
| 打包与导出 | 预检主应用和扩展签名，批量排队构建，从已有归档重新导出 IPA |
| 分发与补传 | 上传到 TestFlight、蒲公英、fir.im、S3 OTA 或自定义 HTTP 服务，补传历史产物 |
| 安装与排障 | 检查 IPA 体积、签名和设备兼容性，重签名、安装到真机并查看日志 |
| 接口调试 | 抓取和对比网络请求，模拟接口响应，从 JSON 或 XML 生成模型 |

## 产品演示

https://github.com/user-attachments/assets/90930d11-b890-4b6a-bdad-ea338010eefb

## 界面预览

点击截图可查看大图。

<table>
  <tr>
    <td width="50%" align="center">
      <b>工程概览</b><br/>
      <img src="docs/assets/screenshot_overview_light.png" alt="工程概览" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>打包与实时日志</b><br/>
      <img src="docs/assets/screenshot_build_dark.png" alt="打包与实时日志" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>打包向导</b><br/>
      <img src="docs/assets/screenshot_wizard_light.png" alt="小白 3 步打包向导" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>证书与描述文件</b><br/>
      <img src="docs/assets/screenshot_signing_dark.png" alt="证书与描述文件管家" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>产物库</b><br/>
      <img src="docs/assets/screenshot_history_dark.png" alt="产物库与构建趋势" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>IPA 体检</b><br/>
      <img src="docs/assets/screenshot_inspector_light.png" alt="IPA 体检仪 2.0" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>真机安装与调试</b><br/>
      <img src="docs/assets/screenshot_devices_dark.png" alt="真机工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>外观主题</b><br/>
      <img src="docs/assets/screenshot_settings_light.png" alt="外观与主题设置" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>Git 暂存与差异</b><br/>
      <img src="docs/assets/screenshot_git_dark.png" alt="代码仓库工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>提交历史</b><br/>
      <img src="docs/assets/screenshot_git_history_light.png" alt="代码仓库提交历史" width="100%" />
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <b>网络抓包</b><br/>
      <img src="docs/assets/screenshot_network_dark.png" alt="网络抓包工作台" width="100%" />
    </td>
    <td width="50%" align="center">
      <b>模型生成</b><br/>
      <img src="docs/assets/screenshot_model_generator_dark.png" alt="多语言 JSON 模型生成器" width="100%" />
    </td>
  </tr>
</table>

**[下载 v1.9.0 DMG](https://github.com/codertj93/IPA-Builder/releases/download/v1.9.0/IPABuilder-v1.9.0-macOS.dmg)** · [返回安装步骤](#快速开始)

## 开发者工具

### 使用命令行

在「环境与设置」中安装 `ipabuilder` 后，可在终端使用以下命令。

```text
ipabuilder build [--project <name>] [--preset <lane>]
ipabuilder inspect <path/to/app.ipa>
ipabuilder resign <path/to/app.ipa>
ipabuilder devices
ipabuilder theme <system|light|dark>
```

### 从源码构建

```bash
git clone https://github.com/codertj93/IPA-Builder.git
cd IPA-Builder
open IPABuilder/IPABuilder.xcodeproj
```

在 Xcode 中选择 IPABuilder 和 My Mac，按 `⌘R` 构建并运行。

## 隐私与许可

配置保存在本机 `~/Library/Application Support/IPABuilder/`，敏感凭据使用 AES-256-GCM 加密。启用分发、符号上传或通知后，应用会按配置将相应内容发送到指定服务。

源码采用 [MIT 许可](LICENSE)，内置字体及其他依赖见[第三方许可](THIRD_PARTY_LICENSES.md)。
