# 医背 iOS · 未签名 IPA 构建仓库

本仓库是「医背」iOS 原生 WKWebView 壳与自动构建脚本。当前主分支同步网页版 **医背 1.53**（`MARKETING_VERSION: 1.53`，`CURRENT_PROJECT_VERSION: 207`）。

## 自动构建

- 推送到 `main` 或手动触发 `.github/workflows/build.yml`（`build-ipa`）。
- 运行环境：GitHub Actions `macos-15-intel`；`xcodegen` 生成工程（优先使用 2.49.1 预编译包，避免 brew 安装耗时），`xcodebuild` 构建未签名 `Release-iphoneos` App，再打包并发布到 GitHub Releases。
- 产物命名：`yibei-1.53-ios-unsigned.ipa`，Release tag 为 `v1.53-<run_number>`。
- 构建时从 <https://chenmoailw.github.io/> 拉取最新 `index.html` 作为 `Yibei/web/index.html`，以 folder reference 方式打进 `Yibei.app/web/`（单文件离线页面，不打包 `legacy-1.47/` 回退副本）。
- 图标取自线上 `icon-512.png` 并用 `sips` 生成 `AppIcon-1024.png`；夜航开机图由线上 `mobile-src/src/splash-night.b64.txt` 解码后生成三档 `LaunchSplash` 图；灵动岛 `LiveIcon` 由线上图标生成 `@3x` 图。

## 当前版本要点（1.53，build 207）

### 灵动岛：只显示未完成且有提醒的待办（方案 A · 待办卡片）

- 数据来源：网页 `yibeiTodoNotify` 的 `items`（未到期提醒）+ `due`（已到期提醒）合并去重，等于「全部未完成且设了提醒」的待办，按到期时间升序（已到期优先）。
- 触发条件：仅当 `yibei.live.enabled` 开启且存在上述待办时创建/更新 Live Activity；**没有这类待办时不启动、不显示空闲图标、不发系统通知**。全部完成 / 删除 / 清除提醒后，`syncTodos` 收到空列表立即 `end` 实时活动，灵动岛同步关闭。
- 锁屏卡片与最大化灵动岛：左「应用图标 + 待办提醒」、右「到期/剩余时间（已到期红标 / x 分钟后 / x 小时后）」，中间待办正文最多 2 行，底部橙条「还有 N 项未完成 · 最早 xx:xx 到期」；点击整卡打开医背。
- 紧凑态：应用图标 + 感叹号（已到期）或未完成数量；最小态：仅应用图标。
- 冷启动：最近一次 pending 列表持久化在 `yibei.live.pending.v153`，网页尚未同步前可先恢复已有实时活动；网页同步为空时关闭。App 回到前台会重新触发网页重排并同步最新状态。
- iOS 系统限制不变：Live Activity 只能由 App 前台发起/更新；后台到点由系统本地通知提醒，点通知或回到 App 后立即同步；活跃约 8 小时 / 锁屏约 12 小时。

### 其他原生能力

- **头像上传**：`WebViewController` 新增 `WKUIDelegate` / `PHPickerViewControllerDelegate`，网页「我的信息 → 点击头像」的 `<input type=file>` 直接拉起系统相册选择器（PHPicker，无需相册权限），压缩为 JPEG 后交给网页，由网页 canvas 裁切 256×256 保存。注：`WKWebView` 的文件选择回调 `runOpenPanelWith` 需 iOS 18.4 及以上，因此该方法标注 `@available(iOS 18.4, *)`；iOS 26 真机可用，旧系统仅不支持头像选图、不影响其他功能。
- **30 天复习通知**：`yibeiNotify` 传入未来 30 天逐日安排（含 due=0 保底提醒），原生按设定时间注册一次性本地通知；`yibeiNotifyTest` 支持 5 秒测试通知（清理排期时不会误删 `yibei-test-*`）。
- **待办本地通知**：`items` 里未到期的提醒仍注册 `yibei-todo-<id>` 一次性系统通知。
- 保留夜航 LaunchScreen、启动隐藏/恢复状态栏、本地备份导出桥接、`WebContent.refreshIfNeeded` 启动静默更新、`NSSupportsLiveActivities` 与通知权限说明。

## 安装说明

Releases 中的 IPA 为**未签名包**，不是 App Store 包。自用需在 Windows 上用 Sideloadly 等工具以个人 Apple ID 免费签名后安装（免费签名 7 天有效，到期重新签名，应用内数据保留）。

> 说明：iOS 原生壳改动在云主机上无法本地编译或真机验证，由 GitHub Actions macOS 构建；灵动岛三态视觉、锁屏卡片、相册选头像与通知授权需安装到 iPhone 后人工复核。
