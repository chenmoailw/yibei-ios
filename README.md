# 医背 iOS · 未签名 IPA 构建仓库

本仓库是「医背」iOS 原生 WKWebView 壳与自动构建脚本。当前主分支同步网页版 **医背 1.50**（`MARKETING_VERSION: 1.50`，`CURRENT_PROJECT_VERSION: 203`）。

## 自动构建

- 推送到 `main` 或手动触发 `.github/workflows/build.yml`（`build-ipa`）。
- 运行环境：GitHub Actions `macos-15`；`xcodegen` 生成工程，`xcodebuild` 构建未签名 `Release-iphoneos` App，再打包并发布到 GitHub Releases。
- 产物命名：`yibei-1.50-ios-unsigned.ipa`，Release tag 为 `v1.50-<run_number>`。
- 构建时从 <https://chenmoailw.github.io/> 拉取最新 `index.html` 作为 `Yibei/web/index.html`，以 folder reference 方式打进 `Yibei.app/web/`。1.50 为单文件离线页面，**不打包** `legacy-1.47/` 回退副本。
- 图标取自线上 `icon-512.png` 并用 `sips` 生成 `AppIcon-1024.png`；夜航开机图由线上 `mobile-src/src/splash-night.b64.txt` 解码后生成三档 `LaunchSplash` 图。

## 当前版本要点（1.50）

- 原生壳新能力：
  - **复习提醒本地排期**：网页通过 `yibeiNotify` 传入未来 14 天逐日到期安排（`schedule: [{date, due}]`），原生壳按设定时间（默认 20:00）逐日注册一次性系统本地通知，应用关闭后仍会提醒；权限被拒时网页显示「去 iPhone 设置开启」，点击后经 `yibeiOpenSettings` 跳转本应用系统设置页；授权状态经 `window.__yb149ApplyNotifyStatus` 回传。
  - **待办提醒**：网页通过 `yibeiTodoNotify` 传入待办时间，原生壳按到期时刻注册一次性本地通知，标题「医背 · 待办提醒」。
  - **相机 / 相册权限说明**：`Info.plist` 新增 `NSCameraUsageDescription`、`NSPhotoLibraryUsageDescription`，修复网页里选择「拍照」时因缺少权限说明导致闪退的问题；相册选择由系统 PHPicker 完成。
  - 保留夜航 LaunchScreen、启动期间隐藏/恢复状态栏、本地备份导出桥接与 `WebContent.refreshIfNeeded` 启动静默更新。
- 版本号 1.50（build 203）。
- 1.50 为纯网页端迭代：发布构建时自动拉取线上 1.50 单文件并校验 `__ybV150Booted`、`v150-orb-morph` 等标记；已安装的 1.49 IPA 启动时也会静默更新到 1.50 网页。
- 网页端 1.50 新增：极光/手账两套完整主题、日月变形按钮、编辑区大标题卡片、三级上下级（按钮带文字、回车同级）、唯一归纳夹改名入口。
- 1.50 修订（版本号仍为 1.50，缓存 `yibei-1.50-v2`）：日间按钮显示深色月牙 + 浅色按键底，夜间按钮显示浅色太阳 + 深色按键底；点击后约 0.62 秒连续变形。

## 安装说明

Releases 中的 IPA 为**未签名包**，不是 App Store 包。自用需在 Windows 上用 Sideloadly 等工具以个人 Apple ID 免费签名后安装（免费签名 7 天有效，到期重新签名，应用内数据保留）。

> 说明：iOS 原生壳的改动在 Windows 上无法本地编译或真机验证，由 GitHub Actions macOS 构建；相册/拍照与通知授权、锁屏后的到点提醒需要安装到 iPhone 后人工复核。

## 1.50 网页端同步说明

原生壳的 Swift/Info.plist 未改动，仅版本号升到 1.50（build 203）并重新打包内置最新 1.50 网页。相机权限说明、通知排期等 1.49 原生能力全部保留；本轮 1.50 的所有 UI 与交互优化均在网页层，旧版 IPA 启动后也能通过线上更新获得。
