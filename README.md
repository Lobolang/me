# iMemEditor（iPhone 16 Pro / iOS 27+ 免越狱悬浮内存修改器）

面向免越狱 iOS 真机（ARM64 / iOS 15–27+）的进程内内存搜索与修改引擎，提供类似安卓 KK / GG 修改器的悬浮球交互体验。

> **免责声明与使用边界**：本项目仅用于个人单机测试、自研 App 内存调试与 Darwin Mach VM 学习研究。不包含任何越狱/内核漏洞利用，不支持跨进程读取未授权 App，请勿用于联机游戏作弊或破坏他人权益。

## 核心特性

- **纯 C++17 Darwin Mach 内存引擎**（`src/core/`）
  - 基于官方 `<mach/vm_map.h>`（`vm_region_recurse_64`、`vm_read_overwrite`、`vm_write`），安全避开不可写/可执行页与未映射地址，不触发 `EXC_BAD_ACCESS` / W^X 崩溃。
  - **自保护隔离存储（Anti-Self-Scan）**：匹配结果数组与 512 KB 扫描缓冲区均分配在专用 `vm_allocate` 隔离页，并自动排除自身 `.dylib` 的 `__DATA` 段与扫描线程栈，防止“搜到自己 / 批量修改把修改器改崩”。
  - 支持 **`I32`、`I64`、`F32`、`F64`** 精确搜索、十六进制（`0x64`）以及范围搜索（`95~105` 或 `99.5..100.5`）。
  - 支持**首次搜索 → 二次筛选 → 单条修改 / 批量修改 → 后台定时锁定（Freeze，30ms/50ms/150ms 可调）**。
- **原生 UIKit 穿透悬浮窗**（`src/ui/`）
  - 完整适配 iOS 15–27 `UIWindowScene` 生命周期与灵动岛安全区。
  - 穿透式 `IMEPassthroughWindow`，悬浮球空闲自动半透明贴边，不影响底层 App 触控；展开面板时自动接管键盘焦点，收起时归还宿主窗口。
- **开箱即用的真机测试靶场**（`demo/`）
  - `iMemEditorDemo.ipa` 已内嵌 `iMemEditor.dylib`，内置金币（I32）、血量（F32，适合验证锁定）、高分（I64）、倍率（F64），侧载到 iPhone 16 Pro 即可 30 秒验证全链路。

## 在 Windows 上获取产物并安装到 iPhone 16 Pro

仓库已配置 GitHub Actions（`.github/workflows/build-ios.yml`），每次推送都会在云端 `macos-15` 环境自动运行 Darwin Mach 单元测试并编译签名产物：

1. 打开仓库的 **Actions** 页面 → 点进最新的 **Build iOS arm64 (iMemEditor)** 成功记录。
2. 在页面底部 **Artifacts** 下载 `iMemEditor-iOS-arm64.zip`，解压得到：
   - `iMemEditorDemo.ipa`（自带靶场，直接验证用）
   - `iMemEditor.dylib`（独立动态库，可注入到其他脱壳 IPA）
3. 在 Windows 上打开 **Sideloadly**，数据线连接 iPhone 16 Pro：
   - **测试靶场**：直接把 `iMemEditorDemo.ipa` 拖进 Sideloadly → 登录 Apple ID → 点击 **Start** 安装。
   - **注入其他脱壳 IPA**：把目标脱壳 `.ipa` 拖进 Sideloadly → 点击 **Advanced Options** → 勾选 **Inject dylibs/frameworks** → 点击 `+dylib/deb/bundle` 选择 `iMemEditor.dylib` → 点击 **Start** 重签安装。
4. 首次在手机上打开前，前往 iPhone **设置 → 通用 → VPN 与设备管理** 信任你的开发者证书；若系统提示，请在 **隐私与安全性 → 开发者模式** 中开启开发者模式。

## 手机端操作流程（类 KK 修改器）

1. 打开 App，点击屏幕边缘的 **`ME`** 悬浮球展开面板。
2. 选择数据类型（如金币选 `I32`，血量选 `F32`），输入当前数值，点 **`首次搜索`**。
3. 点击 **`收起`**，回到 App 里让该数值发生变化（如靶场里点 `+50` 或 `扣血 -12.5`）。
4. 再次点开 **`ME`**，输入变化后的新数值，点 **`二次筛选`**，重复直到剩余 1~5 条结果。
5. 点右侧 **`改`** 修改数值，或点 **`锁`** 锁定该地址（可在 **`锁定`** 页管理开关、周期与锁定值）。

## 目录结构

```text
├── src/
│   ├── core/          # C++17 Mach 内存扫描/修改/锁定核心引擎（含自隔离保护）
│   ├── ui/            # 原生 UIKit 穿透悬浮球与深色面板
│   └── entry/         # dylib 构造入口（自动监听 UIWindowScene 挂载）
├── demo/              # 真机测试靶场 App（iMemEditorDemo）
├── tests/             # Darwin Mach 真实内存扫描/修改/隔离/锁定单元测试
├── scripts/           # macOS 一键构建脚本 & Mach-O 产物硬门禁校验脚本
└── .github/workflows/ # macOS 云端自动测试与 iOS arm64 构建流水线
```
