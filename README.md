# 小米音乐 iOS 版

安卓版「小米音乐」（`com.soundtrack.glass`，原生 Java 后端 + WebView 前端）的 iOS 移植：
Swift 重写本机 127.0.0.1 服务（搜索 / 取链 / 音频代理 / 歌词 / 下载），前端 `index.html + style.css + app.js` 原样复用。

## 目录

```
ios/Sources/            Swift 源码（LocalServer / MiguSource / NeteaseSource / Http / AudioStreamer / Download / WebViewController）
ios/Resources/www/      前端三件套（与安卓版 static 同源）
ios/Resources/Assets.xcassets  图标与启动色
ios/Info.plist          显示名「小米音乐」、后台音频、文件共享、ATS 例外
project.yml             XcodeGen 工程描述（不提交 .xcodeproj）
.github/workflows/ios.yml  GitHub Actions 云端 macOS 构建，产出未签名 IPA
```

## 云端构建（GitHub Actions）

把本仓库推到 GitHub（`main` 分支），Actions 自动跑 `Build iOS IPA`：
`macos-15` runner → `brew install xcodegen` → `xcodegen generate` → `xcodebuild ... CODE_SIGNING_ALLOWED=NO` → 打包 `XiaoMiMusic-unsigned.ipa` 上传为 artifact。

公开仓库的 macOS runner 不扣分钟数；私有仓库按 10 倍计费（每月 2000 分钟免费额度 ≈ 200 分钟 macOS）。

## 装机（Windows 上完成签名）

1. 从 Actions 页面下载 `XiaoMiMusic-ipa` artifact，解压得 `XiaoMiMusic-unsigned.ipa`。
2. 装 [Sideloadly](https://sideloadly.io/)（或 AltStore），数据线连 iPhone。
3. Sideloadly 里选 IPA + 填 Apple ID → Start：
   - 免费 Apple ID：每 7 天重签一次，设备数受限；
   - 付费开发者账号（$99/年）：1 年有效。
4. 手机上首次启动需在「设置 → 通用 → VPN 与设备管理」信任开发者证书。

## 与安卓版的差异

| 安卓 | iOS |
|---|---|
| PlaybackService 前台服务 + WakeLock | AVAudioSession(.playback) + `UIBackgroundModes: audio` |
| 通知栏上一首/播放/下一首 | 锁屏 & 控制中心远程控制（回灌 `#playBtn/#nextBtn/#prevBtn`） |
| DownloadManager 存 音乐/小米音乐 | WKDownload 存 App 的 Documents，Files App 可见（「我的 iPhone → 小米音乐」） |
| addJavascriptInterface | WKUserScript 注入 `window.Native` → `webkit.messageHandlers.native` |