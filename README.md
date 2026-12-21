# 医背 iOS · 未签名 IPA 构建仓库

本仓库是「医背」iOS 原生 WKWebView 壳与自动构建脚本。当前主分支同步网页版 **医背 2.0「青岚」**（`MARKETING_VERSION: 2.0`，`CURRENT_PROJECT_VERSION: 200`）。

## 自动构建

- 推送到 `main` 或手动触发 `.github/workflows/build.yml`（`build-ipa`）。
- 运行环境：GitHub Actions `macos-15-intel`；`xcodegen` 生成工程，`xcodebuild` 构建未签名 `Release-iphoneos` App，再打包并发布到 GitHub Releases。
- 产物命名：`yibei-2.0-ios-unsigned.ipa`，Release tag 为 `v2.0-<run_number>`。
- 构建时从 <https://chenmoailw.github.io/> 拉取最新 `index.html` 作为 `Yibei/web/index.html`，并拉取 `legacy-1.47/index.html` 放入 `Yibei/web/legacy-1.47/index.html`。两者都会以 folder reference 方式打进 `Yibei.app/web/`。
- `legacy-1.47/index.html` 必须在包内：网页版 2.0 的「我的 → 回退 1.47」会打开同源的 `legacy-1.47/index.html`；原版页尾的「← 返回 2.0」按钮回到 `../index.html`。只打包根页面会导致 App 内回退 404。
- 图标取自线上 `icon-512.png` 并用 `sips` 生成 `AppIcon-1024.png`；夜航开机图由线上 `mobile-src/src/splash-night.b64.txt` 解码后生成三档 `LaunchSplash` 图。

## 当前版本要点（2.0）

- 同步网页 2.0：五 Tab（新增「备忘」：待办 / 笔记 / 自由手绘画板）、青岚日间 / 墨青夜间两套外观、主题切换等落定动画再换肤、记忆分 2.0 + FSRS-4.5 排期、精简文案与重排布局。
- iOS 原生壳沿用此前 1.45 的能力：夜航 LaunchScreen、启动期间隐藏状态栏、系统每日复习提醒（默认 20:00，可改时间/开关）、本地备份导出桥接。
- 2.0 的根页面与 legacy-1.47 回退页一并打包，离线可用；`WebContent.refreshIfNeeded` 启动时仍会静默拉取线上根页面更新。
- 版本历史：上一版 Release `v1.45-20`（医背 1.45 iOS 未签名 IPA）仍保留在 Releases 中。

## 安装说明

Releases 中的 IPA 为**未签名包**，不是 App Store 包。自用需在 Windows 上用 Sideloadly 等工具以个人 Apple ID 免费签名后安装（免费签名 7 天有效，到期重新签名，应用内数据保留）。
