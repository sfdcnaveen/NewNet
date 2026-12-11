<div align="center">
  <img src="app_icon.png" width="96" alt="NewNet App Icon" />
  <h1>NewNet</h1>
  <p><strong>A native macOS menu bar companion for private voice dictation, media downloads, network monitoring, music tracking, and everyday Mac utilities.</strong></p>

  <p>
    <a href="https://apple.com/macos"><img src="https://img.shields.io/badge/macOS-Native%20App-000000.svg?logo=apple&style=for-the-badge" alt="macOS Native App" /></a>
    <a href="https://apple.com/mac"><img src="https://img.shields.io/badge/Apple%20Silicon-M1%20or%20Later-F05138.svg?logo=apple&style=for-the-badge" alt="Apple Silicon" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/v/release/sfdcnaveen/NewNet?style=for-the-badge&color=16A34A" alt="Latest Release" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/downloads/sfdcnaveen/NewNet/total?style=for-the-badge&color=0EA5E9" alt="Total Downloads" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6366F1.svg?style=for-the-badge" alt="MIT License" /></a>
  </p>

  <p>
    <a href="#-walkthrough">Walkthrough</a> ·
    <a href="#-overview">Overview</a> ·
    <a href="#-features">Features</a> ·
    <a href="#-installation">Installation</a> ·
    <a href="#-contributing">Contributing</a> ·
    <a href="#-license">License</a>
  </p>
</div>

<br />

<div align="center">
  <img src="docs/assets/newnet-showcase.jpg" alt="NewNet Menu Bar Overview" width="100%" />
</div>

<br />

**NewNet** is crafted specifically for macOS, combining fast downloads, on-device English speech-to-text, live network speeds, music scrobbling, and thoughtful Mac utilities inside a clean translucent menu bar popover.

> [!IMPORTANT]
> **System Requirement:** Designed for **Apple Silicon Macs** (M1 or later).

---

## 🎬 Walkthrough

Explore NewNet in action — live menu bar network speeds, built-in speed tests, audio trimming, adaptive Light and Dark appearances, and everyday Mac utilities:

<div align="center">
  <img src="docs/assets/newnet-demo.gif" alt="NewNet Walkthrough" width="420" />
</div>

---

## ✨ Overview

| Capability | What It Does |
| :--- | :--- |
| **Speech-to-Text** | Private, offline English voice dictation triggered anywhere on your Mac |
| **Media Downloader** | Clean downloads for online videos, audio tracks, and animated GIFs |
| **Audio Cutter** | Trim audio to exact timestamps or create custom iPhone ringtones |
| **Mac Utilities** | Keep Awake timers, Clipboard History, Inverse Mouse Scrolling, Finder Cut & Paste, and Quit on Close |
| **Music Tracking** | Live playback controls and automatic scrobbling for Apple Music and Spotify |
| **Network Monitor** | Real-time menu bar speeds, traffic graph, per-app usage, and Internet speed test |

---

## 🧭 Features

### 🎙 Offline Speech-to-Text
- **Instant Dictation Anywhere:** Press the **Fn** key anywhere on your Mac to start speaking in English, then press it again to stop and insert your text.
- **On-Device Privacy:** After a quick one-time setup inside Settings, all voice transcription runs locally on your Mac with zero audio sent online.
- **Minimal Menu Bar Indicator:** Shows an understated live waveform while listening and clear progress while preparing or transcribing right inside the menu bar.
- **Seamless Insertion:** Types or pastes completed transcripts straight into your active text field, with automatic clipboard fallback.
- **Keep Model Ready (Optional):** Leave the speech engine warm for near-instant repeat dictation, or turn it off to release resources automatically after each session.

---

### ⚡️ Media Downloader & Audio Cutter
- **Clean Media Saving:** Paste any supported video or audio link—or click a recently copied link—to save high-quality video, MP3 audio, or crisp animated GIFs without overwhelming format menus.
- **Precision Audio Cutter:** Set exact start and end timestamps or apply one-click presets like First 30s and First 60s.
- **Custom iPhone Ringtones:** Export trimmed audio directly as ready-to-use iPhone ringtones.
- **Signed-In Downloads:** Optionally reuse your existing browser sign-in for members-only or age-restricted videos.

---

### 🛠 Mac Productivity Utilities
- **☕️ Keep Awake:** Prevent your Mac or display from sleeping indefinitely or with additive countdown timers (15m, 30m, 1h, 2h), optional closed-lid operation, and automatic low-battery safety below 10%.
- **📋 Clipboard History:** Instantly search, filter by content type, and pin recent text snippets, links, images, and copied files.
- **🖱 Inverse Mouse Scrolling:** Flip scroll wheel direction exclusively for external mice while preserving natural trackpad scrolling.
- **✂️ Finder Cut & Paste:** Move files and folders smoothly in Finder using familiar Command-X and Command-V shortcuts.
- **🛑 Quit on Close:** Automatically quit apps when their last window closes while keeping essential browsers and Finder active.

---

### 🎵 Music Tracking & Playback
- **Automatic Scrobbling:** Sync tracks played in **Apple Music** and **Spotify** to **Last.fm** and **ListenBrainz**.
- **Built-In Playback Controls:** View the current track, elapsed progress, and connection status directly from the menu bar panel.

---

### 📊 Network Monitor & Speed Test
- **Live Menu Bar Speeds:** Monitor real-time download (`↓`) and upload (`↑`) speeds cleanly in your menu bar.
- **Activity Graph & Per-App Usage:** Inspect recent network trends, session totals, and optional per-app bandwidth usage.
- **Integrated Speed Test:** Measure download throughput, upload throughput, and connection latency on demand.

---

### 🔒 Built with Native macOS Craft
- **Adaptive Translucent Design:** Feels right at home in macOS Light and Dark modes, with customizable panel scaling (85% to 125%) and customizable tab order.
- **Accessibility First:** Thoughtful **VoiceOver** descriptions across the menu bar and controls, plus tailored visual adaptations for **Reduce Transparency**, **Increase Contrast**, and **Reduce Motion**.
- **Private & Up to Date:** No ads or analytics tracking; your accounts are protected by the macOS Keychain, clipboard history stays strictly on your Mac, and built-in update checks keep you on the latest release.

---

## 🚀 Installation

1. Download the latest disk image from the [Releases](https://github.com/sfdcnaveen/NewNet/releases) page.
2. Open the installer and drag **NewNet** into your **Applications** folder.
3. Launch **NewNet** from Spotlight or Applications.

<details>
<summary><strong>First-Launch Tips & macOS Permissions</strong></summary>

- **First Launch:** Because NewNet is distributed directly outside the Mac App Store, macOS may ask you to confirm opening it. Control-click **NewNet** in **Applications** and choose **Open**, or open **System Settings > Privacy & Security** and select **Open Anyway**.
- **Microphone:** Requested only if you turn on **Audio Transcription**.
- **Accessibility:** Requested only for the global **Fn** dictation shortcut, automatic text insertion, **Clipboard History**, **Finder Cut & Paste**, **Inverse Mouse Scrolling**, and **Quit on Close**.
- **Automation:** Requested only when connecting **Music Tracking** so NewNet can detect the currently playing song.

</details>

---

## 🤝 Contributing

Bug reports, ideas, and pull requests are welcome. Feel free to open an [Issue](https://github.com/sfdcnaveen/NewNet/issues) or submit a Pull Request on GitHub.

---

## 📄 License

Distributed under the **MIT License**. See the [MIT License](LICENSE) for details.
