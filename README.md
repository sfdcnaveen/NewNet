<div align="center">
  <img src="app_icon.png" width="96" alt="NewNet Logo" />
  <h1>NewNet</h1>
  <p><strong>The lightweight, native macOS menu-bar utility suite and media companion.</strong></p>

  <p>
    <a href="https://apple.com/macos"><img src="https://img.shields.io/badge/macOS-15.0+-000000.svg?logo=apple&style=for-the-badge" alt="macOS 15.0+" /></a>
    <a href="https://apple.com/mac"><img src="https://img.shields.io/badge/Apple%20Silicon-arm64-F05138.svg?logo=apple&style=for-the-badge" alt="Apple Silicon" /></a>
    <a href="https://developer.apple.com/swiftui/"><img src="https://img.shields.io/badge/Built%20with-SwiftUI-007AFF.svg?logo=swift&logoColor=white&style=for-the-badge" alt="Built with SwiftUI" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/v/release/sfdcnaveen/NewNet?style=for-the-badge&color=16A34A" alt="Latest Release" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/downloads/sfdcnaveen/NewNet/total?style=for-the-badge&color=0EA5E9" alt="Total Downloads" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6366F1.svg?style=for-the-badge" alt="MIT License" /></a>
  </p>

  <p>
    <a href="#-walkthrough">Walkthrough</a> ·
    <a href="#-features">Features</a> ·
    <a href="#-installation">Installation</a> ·
    <a href="#-build-from-source">Build from Source</a> ·
    <a href="#-contributing">Contributing</a>
  </p>
</div>

<br />

<div align="center">
  <img src="docs/assets/newnet-showcase.jpg" alt="NewNet Liquid Glass Menu Bar Showcase" width="100%" />
</div>

<br />

**NewNet** is an all-in-one macOS menu bar application built natively with **SwiftUI**. Designed around Apple's fluid Liquid Glass aesthetic, it brings high-speed video and audio downloading, custom iPhone ringtone creation, automated music scrobbling, live network monitoring, and everyday macOS productivity utilities into a single lightweight popover.

> [!IMPORTANT]
> **System Requirements:** Built exclusively for **Apple Silicon Macs** (`M1`, `M2`, `M3`, `M4` or later) running **macOS 15.0 or later**.

---

## 🎬 Walkthrough

Explore the full menu-bar experience in action, including live network monitoring, speed testing, audio cutting for `.m4r` ringtones, dark/light appearance switching, and macOS system utilities:

<div align="center">
  <img src="docs/assets/newnet-demo.gif" alt="NewNet macOS Menu Bar Walkthrough" width="420" />
</div>

---

## ✨ Features

| Module | What It Does | Highlights |
| :--- | :--- | :--- |
| **Media Downloader** | Download 4K video, MP3 audio, and GIFs | Powered by `yt-dlp` & `ffmpeg`, clean deduplicated formats, browser cookie auth |
| **Audio Cutter** | Trim tracks with `MM:SS` precision | Native 256 kbps AAC `.m4r` iPhone ringtones & MP3 extraction |
| **macOS Utilities** | System power & workflow enhancements | Keep Awake (clamshell-ready), Finder `⌘X`/`⌘V`, Mouse Inversion, Quit on Close |
| **Clipboard History** | Instant local clipboard manager | Searchable history for text, links, images, and files with pinning |
| **Music Scrobbling** | Dual-service playback tracking | Automatic Apple Music & Spotify sync to Last.fm and ListenBrainz |
| **Network Monitor** | Real-time menu-bar bandwidth & speed test | Live ↑/↓ indicator, Wi-Fi traffic graph, per-app usage, Cloudflare speed test |

---

### ⚡️ Media Downloader & Audio Cutter
- **High-Resolution Video Downloads:** Download videos up to **4K** from YouTube, Twitter/X, Reddit, Vimeo, and hundreds of supported platforms with clean, deduplicated format selection.
- **Audio Cutter (`MM:SS`):** Trim any song or clip to an exact segment using an interactive time-range selector with live duration calculation and quick presets (`Full Track`, `First 30s`, `First 60s`).
- **Native iPhone Ringtones (`.m4r`):** Export trimmed audio directly to Apple's native **256 kbps AAC `.m4r`** format, preserving dynamic bass and crisp transients ready for your iPhone.
- **MP3 & Animated GIFs:** Extract full-length MP3 tracks or convert video clips into smooth GIFs with customizable duration presets.
- **Browser Cookie Support:** Connect Safari or Chromium-based browsers to download age-restricted or member-only media without bot verification errors.

---

### 🛠 macOS Productivity Utilities
- **☕️ Keep Awake:** Prevent your Mac and display from sleeping indefinitely or for timed presets (`15m`, `30m`, `1h`, `2h`). Supports **clamshell mode** so your MacBook stays awake even with the lid closed, and automatically releases assertions below **10% battery**.
- **📋 Clipboard History:** Instant, local-only searchable clipboard manager for text, links, images, and files. Filter by category and pin frequently used items with zero cloud sync.
- **🖱 Inverse Mouse Scrolling:** Reverses scroll wheel direction on external mice while preserving native trackpad and Magic Mouse gestures.
- **✂️ Finder Cut & Paste:** Move files directly in Finder using familiar **`⌘X`** and **`⌘V`** shortcuts.
- **🛑 Quit on Close:** Automatically quits background apps when their last window is closed to reclaim memory, while protecting essential apps like browsers and Finder.

---

### 🎵 Music Scrobbling
- **Dual-Service Sync:** Automatically scrobbles listening history to both **Last.fm** and **ListenBrainz** independently.
- **Automatic Player Detection:** Detects currently playing tracks, artists, and artwork from **Apple Music** and **Spotify**.
- **Menu-Bar Mini Player:** View playback progress, scrobble eligibility status, recent scrobbles, and control playback directly from the popover.

---

### 📊 Network Bandwidth Monitor & Speed Test
- **Menu-Bar Speed Indicator:** Compact live upload (`↑`) and download (`↓`) speeds right in your macOS menu bar.
- **Live Traffic Graph:** Real-time Wi-Fi throughput graph with session totals.
- **Per-App Bandwidth Attribution:** Inspect which active applications are consuming bandwidth right now.
- **Built-in Speed Test:** Multi-threaded download, upload, and latency testing powered by Cloudflare.

---

### 🔒 Privacy, Design & Updates
- **100% Local & Private:** Zero ads and zero personal telemetry. Clipboard history and preferences stay on your Mac, and credentials are stored securely in macOS Keychain.
- **Native Liquid Glass UI:** Adaptive light and dark appearance, Dynamic Type support, and customizable menu-bar panel scaling (`85%` to `125%`).
- **Automatic Verified Updates:** Silent background update checks and one-click upgrades powered by **Sparkle** with EdDSA (`Ed25519`) signature verification.

---

## 🚀 Installation

1. Download the latest **`NewNet.dmg`** from the [Releases](https://github.com/sfdcnaveen/NewNet/releases) page.
2. Open the disk image and drag **`NewNet.app`** into your **`Applications`** folder.
3. Launch **NewNet** from Spotlight or Applications.

<details>
<summary><strong>First-Launch Tips & macOS Permissions</strong></summary>

- **Gatekeeper (Unsigned Build):** If macOS prevents opening the app on first launch, right-click `NewNet.app` in Applications and choose **Open**, or go to **System Settings > Privacy & Security** and click **Open Anyway** (see [docs/UPDATES.md](docs/UPDATES.md)).
- **Accessibility Permission:** Required only if you enable **Clipboard History**, **Finder Cut & Paste**, **Quit on Close**, or **Inverse Mouse Scrolling**.
- **Automation Permission:** Prompted when enabling **Music Scrobbling** so NewNet can read track metadata from Apple Music or Spotify.

</details>

---

## 🛠 Build from Source

NewNet builds cleanly using the checked-in Xcode project and `Makefile` automation (isolated under `build/`):

```bash
git clone https://github.com/sfdcnaveen/NewNet.git
cd NewNet

# Check toolchain and project configuration
make diagnose

# Build and run the unit test suite
make build
make test
```

To open in Xcode directly:

```bash
open NewNet.xcodeproj
```

To package a distributable Release DMG (automatically bundling `arm64` `ffmpeg` and `yt-dlp` binaries):

```bash
make package
```

---

## 🧩 Tech Stack & Documentation

- **UI & Platform:** SwiftUI, AppKit (`NSStatusItem` / menu bar), CoreGraphics / IOKit power assertions
- **Media Engine:** `yt-dlp` and static `ffmpeg` (`arm64`)
- **Updates:** [Sparkle](https://sparkle-project.org) with Ed25519 signature verification ([Update Architecture](docs/UPDATES.md))
- **More Docs:** [Changelog](CHANGELOG.md) · [Contributing Guide](CONTRIBUTING.md) · [Homebrew Cask Notes](docs/HOMEBREW_SUBMISSION.md)

---

## 🤝 Contributing

Contributions, bug reports, and feature ideas are always welcome! Check out [CONTRIBUTING.md](CONTRIBUTING.md) to get started, or open an [Issue](https://github.com/sfdcnaveen/NewNet/issues) / Pull Request against `main`.

---

## 📄 License

Distributed under the **MIT License**. See [LICENSE](LICENSE) for full details.
