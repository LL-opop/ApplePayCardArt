# ApplePayCardArt

> **English Summary**: Open-source iOS 15+ Rootless (`iphoneos-arm64`) tweak to customize Apple Pay & Wallet card artwork. Two-finger tap any card in the Wallet app to pick a photo via `PHPickerViewController`, configure per-card skins, and toggle between **Full Overlay** and **Background-Only** mode (preserving the original card suffix). Visual-only UI overlay; never touches payment credentials or transactions.

一款面向 iOS Rootless（无根越狱）环境的开源 Apple Pay / 钱包自定义卡面插件。支持在系统「钱包」App 内直接通过**双指轻点卡面**呼出相册换图，实现“一卡一皮肤”，自动适配中英文界面，并同步生效于双击侧边键弹出的 Apple Pay 刷卡界面。

> [!WARNING]
> **免责声明**：本项目完全开源，仅用于 iOS 逆向工程与 Theos/Logos 插件开发技术学习与交流。插件仅修改本地界面渲染图层，不触碰任何支付凭证、卡号数据或 Apple Pay 交易流程。

---

## 核心特性

- **一卡一皮肤（按 `PKPass.uniqueID` 独立保存）**：支持同时为银行卡、交通卡、门禁卡等不同卡片分别设置专属卡面，互不干扰。
- **内置系统相册选图（`PHPickerViewController`）**：
  - 打开系统「钱包」App，在任意一张卡面上**双指轻点**即可呼出菜单，直接从系统相册挑选图片；
  - 采用苹果现代隐私相册选择器，无需申请全局相册权限、无闪退风险，换图后即时广播刷新。
- **双显示模式自由切换**：
  - **仅换背景模式**：精准对齐原卡真实内容区域（扣除 `shadowInsets` 阴影留白与苹果连续圆角 `kCACornerCurveContinuous`），并在卡片左下角自动补充渲染原卡尾号（`•••• 1234`），保留实用信息；
  - **全覆盖纯净模式**：完整展示自定义卡面图片，适合全屏定制设计图。
- **钱包与双击侧边键支付页同步生效**：
  - 同时注入 `Passbook`、`PassbookUIService`、`PassbookUISceneService` 三个进程；
  - 通过共享目录 `/var/jb/var/mobile/ApplePayCardArt` 共享卡面图片与模式配置，刷卡弹窗与钱包列表保持一致，并内置 `NSCache` 内存缓存保证 120Hz 滑动流畅。

---

## 环境要求

- **系统版本**：iOS 15.0 及以上（实测环境：iPhone 14 Pro Max / iOS 16.5 / Dopamine Rootless）
- **越狱环境**：Rootless 无根越狱（Dopamine、palera1n 等）
- **支持架构**：`arm64`（A9 ～ A11）与 `arm64e`（A12 ～ A16）全系列 64 位设备

---

## 使用方式

1. 安装插件后，打开系统 **「钱包（Wallet）」** App；
2. 点开你想更换卡面的银行卡或交通卡，用**两根手指同时轻点卡面**；
3. 在弹出的菜单中可以：
   - **从相册选择图片**设置当前卡片的专属卡面；
   - **切换显示模式**（仅换背景 / 全覆盖）；
   - **恢复默认卡面**，随时一键还原。

---

## 安装方式

### 方式一：直接下载 Release 安装（推荐）
1. 前往本仓库 [Releases](https://github.com/LL-opop/ApplePayCardArt/releases) 页面下载最新 `com.llopop.applepaycardart_x.x.x_iphoneos-arm64.deb`；
2. 通过 Sileo / Zebra / Filza 安装，安装后会自动重启钱包相关进程（无需注销桌面）。

### 方式二：自行通过 Theos 编译

```bash
git clone https://github.com/LL-opop/ApplePayCardArt.git
cd ApplePayCardArt

# 编译正式版 Rootless .deb
make package FINALPACKAGE=1

# 或直接编译并安装到已连接 SSH 的越狱设备
make package install FINALPACKAGE=1
```

---

## 卸载方式

在 Sileo / Zebra 中搜索 `ApplePayCardArt` 卸载，或在终端执行：

```bash
dpkg -r com.llopop.applepaycardart
killall Passbook PassbookUIService PassbookUISceneService 2>/dev/null || true
```

---

## 开源协议

本项目基于 [GNU GPL-3.0 License](LICENSE) 开源。任何二次修改与再分发必须同样遵循 GPL-3.0 协议开源并保留原作者署名。
