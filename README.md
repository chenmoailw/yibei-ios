# 医背 iOS · 未签名 IPA 构建仓库

本仓库是「医背」iOS 原生 WKWebView 壳与自动构建脚本。当前主分支同步网页版 **医背 1.48**（`MARKETING_VERSION: 1.48`，`CURRENT_PROJECT_VERSION: 201`）。

## 自动构建

- 推送到 `main` 或手动触发 `.github/workflows/build.yml`（`build-ipa`）。
- 运行环境：GitHub Actions `macos-15-intel`；`xcodegen` 生成工程，`xcodebuild` 构建未签名 `Release-iphoneos` App，再打包并发布到 GitHub Releases。
- 产物命名：`yibei-1.48-ios-unsigned.ipa`，Release tag 为 `v1.48-<run_number>`。
- 构建时从 <https://chenmoailw.github.io/> 拉取最新 `index.html` 作为 `Yibei/web/index.html`，以 folder reference 方式打进 `Yibei.app/web/`。1.48 为单文件离线页面，**不再打包** `legacy-1.47/` 回退副本（`legacy-1.47/` 目录也已从线上站点移除）。
- 图标取自线上 `icon-512.png` 并用 `sips` 生成 `AppIcon-1024.png`；夜航开机图由线上 `mobile-src/src/splash-night.b64.txt` 解码后生成三档 `LaunchSplash` 图。

## 当前版本要点（1.48）

- 以 1.47 原版为底的旧版式与交互，保留新评分 + FSRS-4.5 排期、备忘录（待办 / 笔记 / 画板）；主题弹窗新增「青岚」，静笺 / 青岚 / 经典三套主题均支持日间 / 夜间切换。
- iOS 原生壳沿用此前能力：夜航 LaunchScreen、启动期间隐藏状态栏、系统每日复习提醒（默认 20:00，可改时间/开关）、本地备份导出桥接。
- `WebContent.refreshIfNeeded` 启动时会静默拉取线上根页面更新（`yibei://app/index.html` 优先读本机更新副本，离线兜底读 App 包内置 1.48 页面）。
- 版本号 1.48（build 201），高于 2.0 的 build 200，可按升级方式安装；上一版 Release `v2.0-21` 仍保留在 Releases 中。

## 安装说明

Releases 中的 IPA 为**未签名包**，不是 App Store 包。自用需在 Windows 上用 Sideloadly 等工具以个人 Apple ID 免费签名后安装（免费签名 7 天有效，到期重新签名，应用内数据保留）。
