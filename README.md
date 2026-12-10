<div align="center">
  <img src="app_icon.png" width="96" alt="NewNet Logo" />
  <h1>NewNet</h1>
  <p><strong>Your everyday macOS menu bar companion for downloads, voice dictation, network tracking, and Mac utilities.</strong></p>

  <p>
    <a href="https://apple.com/macos"><img src="https://img.shields.io/badge/macOS-Compatible-000000.svg?logo=apple&style=for-the-badge" alt="macOS" /></a>
    <a href="https://apple.com/mac"><img src="https://img.shields.io/badge/Apple%20Silicon-Supported-F05138.svg?logo=apple&style=for-the-badge" alt="Apple Silicon" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/v/release/sfdcnaveen/NewNet?style=for-the-badge&color=16A34A" alt="Latest Release" /></a>
    <a href="https://github.com/sfdcnaveen/NewNet/releases"><img src="https://img.shields.io/github/downloads/sfdcnaveen/NewNet/total?style=for-the-badge&color=0EA5E9" alt="Total Downloads" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6366F1.svg?style=for-the-badge" alt="MIT License" /></a>
  </p>

  <p>
    <a href="#-walkthrough">Walkthrough</a> ·
    <a href="#-features">Features</a> ·
    <a href="#-installation">Installation</a> ·
    <a href="#-contributing">Contributing</a> ·
    <a href="#-license">License</a>
  </p>
</div>

<br />

<div align="center">
  <img src="docs/assets/newnet-showcase.jpg" alt="NewNet Menu Bar Showcase" width="100%" />
</div>

<br />

**NewNet** is a clean, lightweight macOS menu bar app that brings video and audio downloads, offline speech-to-text dictation, live network speeds, music tracking, and everyday Mac utilities together in one place.

> [!IMPORTANT]
> **Requirements:** Designed for **Apple Silicon Macs** (`M1` or later).

---

## 🎬 Walkthrough

Take a quick look at NewNet in action — live network speeds, speed tests, audio trimming, light and dark appearance modes, and quick Mac utilities:

<div align="center">
  <img src="docs/assets/newnet-demo.gif" alt="NewNet Walkthrough" width="420" />
</div>

---

## ✨ Features

| Tool | What It Does |
| :--- | :--- |
| **Speech-to-Text** | Offline English voice dictation from anywhere on your Mac |
| **Media Downloader** | Download online videos, audio tracks, and animated GIFs |
| **Audio Cutter** | Trim clips and create custom MP3s or iPhone ringtones |
| **Mac Utilities** | Keep Awake, Clipboard History, Inverse Mouse Scrolling, Finder Cut & Paste, Quit on Close |
| **Music Tracking** | Automatic tracking for Apple Music and Spotify with Last.fm and ListenBrainz |
| **Network Monitor** | Live upload and download speeds, traffic graph, per-app usage, and speed test |

---

### 🎙 Speech-to-Text
- **Instant Voice Dictation:** Press the **`Fn`** key anywhere to start dictating in English, and press it again to stop and transcribe.
- **Runs Offline:** After a one-time in-app download, voice transcription works privately on your Mac without sending audio anywhere.
- **Menu Bar Status:** A minimal indicator in the menu bar shows when NewNet is listening, loading, or transcribing.
- **Automatic Paste:** Inserts transcribed text straight into your active app or copies it to your clipboard.
- **Keep Model Ready (Optional):** Keep the speech model loaded in memory for faster repeat dictation, or leave it off to save memory until you need it.

---

### ⚡️ Media Downloader & Audio Cutter
- **Video & Audio Downloads:** Save high-resolution videos, MP3 audio tracks, and animated GIFs from supported sites cleanly without cluttered format lists.
- **Audio Trimming:** Cut any track to the exact start and end time you want, with quick presets like `First 30s` and `First 60s`.
- **iPhone Ringtones:** Export trimmed audio directly as custom `.m4r` iPhone ringtones.
- **Browser Cookie Support:** Optionally sign in through your existing browser session for restricted videos.

---

### 🛠 Mac Productivity Utilities
- **☕️ Keep Awake:** Keep your Mac and screen awake indefinitely or on a timer (`15m`, `30m`, `1h`, `2h`), with support for keeping your Mac awake when the lid is closed and automatic battery protection below `10%`.
- **📋 Clipboard History:** Quickly search, filter, and pin recent text, links, images, and files copied on your Mac.
- **🖱 Inverse Mouse Scrolling:** Flip scroll wheel direction for external mice while keeping your trackpad natural scrolling unchanged.
- **✂️ Finder Cut & Paste:** Move files directly in Finder using `⌘X` and `⌘V`.
- **🛑 Quit on Close:** Automatically quit apps when you close their last window while keeping essential apps like browsers and Finder open.

---

### 🎵 Music Tracking
- **Automatic Sync:** Track what you listen to in **Apple Music** and **Spotify** to **Last.fm** and **ListenBrainz**.
- **Mini Controls:** See the current track, artwork, and playback controls right inside the menu bar panel.

---

### 📊 Network Monitor & Speed Test
- **Menu Bar Speeds:** View live upload (`↑`) and download (`↓`) speeds directly in your menu bar.
- **Traffic & App Usage:** Check your real-time connection graph and see which apps are using your network.
- **Built-in Speed Test:** Measure download speed, upload speed, and latency anytime.

---

### 🔒 Private & Easy to Use
- **Stays on Your Mac:** No ads, no tracking, and your clipboard history and dictation never leave your device.
- **Clean Adaptive Design:** Matches light and dark macOS appearances and lets you scale the menu bar panel size (`85%` to `125%`).
- **Automatic Update Checks:** Check for new releases right from Settings.

---

## 🚀 Installation

1. Download **`NewNet.dmg`** from the [Releases](https://github.com/sfdcnaveen/NewNet/releases) page.
2. Open the disk image and drag **`NewNet.app`** into your **`Applications`** folder.
3. Open **NewNet** from Spotlight or Applications.

<details>
<summary><strong>First-Launch Tips & Permissions</strong></summary>

- **Opening for the First Time:** Because NewNet is distributed outside the Mac App Store, macOS may ask you to confirm opening it. Right-click `NewNet.app` in Applications and choose **Open**, or go to **System Settings > Privacy & Security** and click **Open Anyway**.
- **Microphone:** Needed only if you enable **Audio Transcription**.
- **Accessibility:** Needed only for the global `Fn` dictation shortcut, automatic pasting, and utilities like **Clipboard History**, **Finder Cut & Paste**, **Inverse Mouse Scrolling**, and **Quit on Close**.
- **Automation:** Asked only when enabling **Music Tracking** so NewNet can see the currently playing song.

</details>

---

## 🤝 Contributing

Bug reports, suggestions, and pull requests are welcome. Feel free to open an [Issue](https://github.com/sfdcnaveen/NewNet/issues) or submit a Pull Request on GitHub.

---

## 📄 License

Distributed under the **MIT License**. See [LICENSE](LICENSE) for details.
