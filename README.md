# WordCraft for iPadOS 15.1 — 纯 Objective-C 壳

## 这是什么

原版 `WordCraft-0.18.1.ipa` 用 **Swift 写的 `CraftShell` 壳**加载内置的 `web/*.wasm`，
那个 Swift 壳引用了 iOS 17 才有的运行时符号（`swift_getTypeByMangledNameInContext2` 等），
所以在 iPadOS 15/16 上启动即闪退。

本工程**用纯 Objective-C 重写了这个壳**，不链接 Swift 运行时，因此可以在 iPadOS 15.1+ 上运行。
应用本体（`web/` 里的 61 MB WASM）原封不动来自原版 IPA，功能完全一致。

注入脚本、WebView 配置、blob 下载桥接均照搬原壳，行为对齐。

## 为什么最低是 15.1 而不是 15.0

`web/*.wasm` 的 `target_features` 含 `reference-types`，该特性在 iOS/iPadOS **15.1** 的
WebKit 才支持；15.0 会 WASM 编译失败。其余特性（bulk-memory、multi-value、sign-ext 等）
15.0+ 均支持。故 Deployment Target = **15.1**。

## 目录结构

```
.
├── shell/                    # 纯 Objective-C 壳源码
│   ├── main.m
│   ├── AppDelegate.h/.m      # 启动本地服务器 + 创建窗口
│   ├── ViewController.h/.m   # WKWebView + 注入脚本 + 下载桥接
│   └── ACLocalServer.h/.m    # BSD socket 静态 HTTP 服务（支持 Range/WASM MIME）
├── web/                      # 原版 IPA 内的网页/WASM 资源（原封不动）
├── Info.plist                # 复制原包关键配置 + MinimumOSVersion 15.1
├── project.yml               # XcodeGen 配置
├── build-local.sh            # 本地编译脚本（需 Xcode）
└── .github/workflows/build-ipa.yml   # GitHub Actions 云端编译
```

## 如何拿到 IPA（本机没有 Xcode 也能做）

### 方法 A：GitHub Actions 云端编译（推荐）

1. 在 GitHub 新建一个**私有仓库**（例如 `wordcraft-ios15`）。
2. 把本目录所有文件上传到该仓库（包括隐藏的 `.github/` 目录、`web/` 整个目录）。
   ```bash
   cd /Users/yz/WorkBuddy/2026-11-11-18-35-34/wordcraft-ios15
   git init
   git add -A
   git commit -m "WordCraft iOS 15 shell"
   git remote add origin https://github.com/<你的用户名>/wordcraft-ios15.git
   git push -u origin main
   ```
   > 注意：`web/` 里的 wasm 有 61 MB，GitHub 单文件上限是 100 MB，OK。
   > 但整个仓库接近 59 MB，push 可能需要一两分钟。
3. 打开仓库 → **Actions** 标签 → 找到 `Build WordCraft IPA for iPadOS 15.1` →
   点 **Run workflow**。
4. 等编译完成（约 3–6 分钟），在本次运行的页面底部 **Artifacts** 里下载
   `WordCraft-iPadOS15`（zip 包，里面是 `WordCraft-iPadOS15.ipa` 和 SHA-256 校验文件）。

### 方法 B：本地编译（需先装 Xcode）

装好 Xcode 后：

```bash
sudo xcode-select -s /Applications/Xcode.app
brew install xcodegen
cd /Users/yz/WorkBuddy/2026-11-11-18-35-34/wordcraft-ios15
./build-local.sh
```

## 安装到 iPad

GitHub Actions 产出的是 **ad-hoc 签名**的 IPA，不能直接装到未越狱设备。必须重签：

1. 用 **Sideloadly**（Mac 上）载入 IPA，填你的 Apple ID，点 Start 签名安装。
2. 或用 **AltStore / SideStore / 爱思助手** 重签（爱思可能对 61 MB 包较慢）。
3. 免费 Apple ID：7 天有效期，需定期续签；最多 3 个侧载 App。

## 验证

打开 App 后应看到 WordCraft 界面（不是黑屏/白屏）。若加载失败，屏幕会显示错误信息。
可测试：打开样本文档、输入文字、导出一个文件（导出会走系统分享菜单保存到「文件」）。

## 已知边界

- 这是**社区重写**，不是官方构建；原版 IPA 里的签名、Bundle ID 都换了
  （`com.artcraft.wordcraft.ios15`），与原版可共存。
- WebGPU 在 iPadOS 15 不可用，壳已强制走 WebGL2（和原壳一致）。
- 若 iPadOS 15.0，请升级到 15.1+ 再装。
- 未做真机验证（本机无 iOS 设备/无 Xcode）；静态检查已通过，逻辑照搬原壳。
