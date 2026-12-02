<div align="center">

<img src="assets/icon.svg" alt="UsageInfo Icon" width="112" height="112" />

# UsageInfo

**Native macOS Liquid Glass menu bar monitor, desktop widget & 90-day local usage analytics for AI coding plans.**

Track **Claude Code**, **Google Antigravity (Gemini + Claude)**, **OpenAI Codex**, **Cursor**, **Windsurf**, **Copilot**, and **OpenRouter** in real time — **zero sign-in required** for local coding agents.

[![CI](https://github.com/suriyavasan/usageinfo/actions/workflows/ci.yml/badge.svg)](https://github.com/suriyavasan/usageinfo/actions/workflows/ci.yml)
[![Latest Release](https://img.shields.io/github/v/release/suriyavasan/usageinfo?color=0A84FF&label=Release)](https://github.com/suriyavasan/usageinfo/releases/latest)
[![Homebrew](https://img.shields.io/badge/Homebrew-suriyavasan%2Ftap-FBB040?logo=homebrew&logoColor=white)](https://github.com/suriyavasan/homebrew-tap)
[![Platform](https://img.shields.io/badge/macOS-14%2B%20%C2%B7%20Tahoe%20Liquid%20Glass-111827?logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-22C55E.svg)](LICENSE)

[**Install**](#-installation) · [**Gatekeeper / Unsigned Fix**](#-macos-gatekeeper--unsigned-app-note) · [**Features**](#-visual-tour) · [**Providers**](#-supported-providers) · [**CLI**](#-command-line-interface-usageinfo) · [**Build from Source**](#-build-from-source)

<br />

<img src="docs/assets/demo.gif" alt="UsageInfo Interactive Demo" width="920" />

</div>

---

## ✨ Highlights

- **Zero-Sign-In Local Detection** — Reads live plan windows, reset timers, active context tokens, and session JSONL logs directly from your local machine (`~/.claude`, Antigravity loopback RPC, `~/.codex`, Cursor local SQLite). No proxy servers, no browser re-logins.
- **Multi-Logo Menu Bar Tray** — Pin a single model limit with one click (`+ Show in Bar`) right from any card, or enable **Multiple Limits** in Settings to display several provider logos + live percentages side-by-side in your macOS status bar (`Claude 82% | Antigravity Gemini 54% | Cursor 76%`).
- **Dedicated Antigravity Dual-Model Quotas** — Automatically discovers your local Antigravity language server and separates **Gemini Models** (5-Hour + Weekly, primary) and **Claude Models** (5-Hour + Weekly) into independent containers.
- **90-Day SQLite Usage & Cache Savings Analytics** — Incrementally indexes local session logs (`WAL` mode + `FSEvents` mtime/size watermarking) to compute equivalent API spend, prompt cache savings, token breakdowns, and top models across `24h`, `7d`, `30d`, and `90d`.
- **Native macOS Tahoe Liquid Glass** — Built with pure Swift 6, SwiftUI, Swift Charts, and AppKit (`NSGlassEffectView` on macOS 26 Tahoe with seamless `NSVisualEffectView` fallback on macOS 14 Sonoma & 15 Sequoia), plus a draggable **Floating Desktop Widget** and bundled **`usageinfo` CLI**.
- **100% Offline & Private** — Zero analytics, zero telemetry, zero cloud sync. Every byte stays in `~/Library/Application Support/UsageInfo/`.

---

## 📦 Installation

### Option 1: Homebrew Tap *(Recommended)*

Installing via Homebrew automatically links both **`UsageInfo.app`** and the **`usageinfo` CLI**, and strips macOS Gatekeeper quarantine out of the box:

```bash
brew tap suriyavasan/tap
brew install --cask usageinfo
```

Or in a single command:

```bash
brew install --cask --no-quarantine suriyavasan/tap/usageinfo
```

To upgrade later:

```bash
brew upgrade --cask usageinfo
```

---

### Option 2: One-Line Installer Script

Downloads the latest Apple Silicon release `.zip`, installs `/Applications/UsageInfo.app`, clears macOS quarantine attributes, symlinks `usageinfo`, and launches the app:

```bash
curl -fsSL https://raw.githubusercontent.com/suriyavasan/usageinfo/main/scripts/install.sh | bash
```

---

### Option 3: Manual Download (`.dmg` / `.zip`)

1. Download **`UsageInfo-1.0.0-arm64.dmg`** (or `.zip`) from [**GitHub Releases**](https://github.com/suriyavasan/usageinfo/releases/latest).
2. Open the `.dmg` and drag **`UsageInfo.app`** into **`/Applications`**.
3. Clear the macOS Gatekeeper quarantine flag once (see right below) and launch **UsageInfo**.

---

## 🔓 macOS Gatekeeper / Unsigned App Note

> [!IMPORTANT]
> **Why does macOS show an "unverified developer" or "damaged" prompt on manual downloads?**
> UsageInfo is free, 100% open-source software and is **ad-hoc signed** rather than notarized with a paid `$99/yr` Apple Developer ID certificate. When downloaded manually via a web browser, macOS attaches a `com.apple.quarantine` extended attribute that blocks first launch.

If you installed via **Homebrew** (`suriyavasan/tap`) or the **one-line `install.sh` script**, quarantine is removed automatically. If you downloaded the `.dmg` or `.zip` manually, run **one** of the following once after copying `UsageInfo.app` to `/Applications`:

### Fix A — Single Terminal Command *(Fastest)*

```bash
xattr -dr com.apple.quarantine "/Applications/UsageInfo.app" && open "/Applications/UsageInfo.app"
```

### Fix B — Bundled Unlock Helper

Double-click **`Unlock Gatekeeper (Run Once).command`** inside the mounted `UsageInfo` DMG, or from a cloned repo run:

```bash
./scripts/unlock-macos.sh
```

### Fix C — macOS System Settings GUI

1. Try opening **UsageInfo.app** once, then click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to Security, and click **Open Anyway** next to *UsageInfo*.

---

## 🖼️ Visual Tour

### 1. Connected Plans & One-Click Status Bar Switching

View every active AI coding plan at a glance in **All** view, toggle `% left` (battery style) vs `% used`, and click **`+ Show in Bar`** on any plan or model container to pin it directly to your macOS top menu bar.

<div align="center">
  <img src="docs/assets/popover-all.png" alt="UsageInfo All Connected Plans and Multi-Logo Status Bar" width="880" />
</div>

---

### 2. Deep Provider Views — Claude Code & Antigravity Dual-Model Containers

- **Claude Code:** 5-Hour rolling window, Weekly window, scoped model caps (e.g. Opus Weekly), 7-day surface split (`Claude Code` vs `Cowork` vs `Chats`), live project context window headroom, and burn-rate pacing forecast.
- **Antigravity:** Queries the local Antigravity language server (`RetrieveUserQuotaSummary`) to render dedicated **Gemini Models** (primary) and **Claude Models** containers — each with independent 5-Hour & Weekly limits and its own `+ Show in Bar` button.

<div align="center">
  <img src="docs/assets/popover-claude-antigravity.png" alt="Claude Code and Antigravity Gemini & Claude Quota Containers" width="880" />
</div>

---

### 3. 90-Day Local Usage, Cost & Prompt Cache Savings Dashboard

Switch to the compact **Usage** tab inside the popover or open the full native **Usage & Limits** window (`⌘D` / `Dashboard ↗`) to explore daily API-equivalent spend, cached vs uncached input tokens, output tokens, and cache hit savings across all indexed local agents.

<div align="center">
  <img src="docs/assets/dashboard-analytics.png" alt="UsageInfo 30-Day and 90-Day Native Usage Analytics Dashboard" width="900" />
</div>

---

### 4. Multi-Logo Status Bar Customization

Choose between **Single Limit** mode or **Multiple Limits** mode in Settings — complete with a live top-tray preview and per-model vector logos so you always know which percentage belongs to Claude, Antigravity Gemini, Antigravity Claude, Codex, or Cursor.

<div align="center">
  <img src="docs/assets/settings-statusbar.png" alt="UsageInfo Status Bar Settings and Live Multi-Logo Preview" width="880" />
</div>

---

## 🔌 Supported Providers

| Provider | Zero-Sign-In Source | Windows & Metrics Tracked |
| :--- | :--- | :--- |
| **Claude Code** | `~/.claude/projects/**/*.jsonl`, `~/.claude.json`, statusline bridge (`~/.config/usageinfo/claude-status.json`), Keychain OAuth | 5-Hour Window, Weekly Window, Scoped Weekly (Opus/Sonnet), 7d Surface Split, Active Context Tokens, 90d Token & Cost Analytics |
| **Antigravity** | Local `language_server_macos` loopback RPC (`RetrieveUserQuotaSummary` / `GetUserStatus`) + `state.vscdb` fallback | **Gemini Models** (5-Hour + Weekly, primary) & **Claude Models** (5-Hour + Weekly) in separate containers |
| **OpenAI / Codex** | `~/.codex/sessions/**/*.jsonl` & `~/.codex/auth.json` | 5-Hour Window, Weekly Window, Local Session Token & Cost Indexing |
| **Cursor** | `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` + Cursor Usage API | Included Cycle Pool, Frontier / On-Demand API Pool, Reset Cycle |
| **Windsurf** | Local `~/.codeium` / `~/Library/Application Support/Windsurf` | Monthly Prompt & Flow Action Credits |
| **GitHub Copilot** | `~/.config/github-copilot` | Monthly Premium Request Quota |
| **OpenRouter** | API Key stored in macOS Keychain | Credits Used, Remaining Balance & Spend Cap |
| **Custom Script** | Any local executable outputting JSON | Custom `5h`, `weekly`, `daily`, or `monthly` quota windows |

---

## 💻 Command-Line Interface (`usageinfo`)

UsageInfo bundles a fast, zero-dependency companion CLI binary (`UsageInfo.app/Contents/Resources/usageinfo`, automatically linked to `/opt/homebrew/bin/usageinfo` when installed via Homebrew or `install.sh`):

```bash
# Pretty terminal summary of all enabled AI plan quotas
usageinfo status

# Machine-readable JSON output (ideal for tmux, SketchyBar, Raycast, or scripts)
usageinfo status --json

# Check a single provider
usageinfo status --provider antigravity

# Auto-detect installed AI coding tools on this Mac
usageinfo detect

# Inspect recent SQLite quota history snapshots
usageinfo history --provider claude --hours 24
```

---

## 🛠️ Requirements & Build from Source

### Requirements

- **macOS 14.0 (Sonoma)** or newer — optimized with native `NSGlassEffectView` Liquid Glass on **macOS 26 (Tahoe)**
- **Apple Silicon (`arm64`)** (or Universal build from source with Swift 6.0+)

### Build, Test & Package Locally

```bash
git clone https://github.com/suriyavasan/usageinfo.git
cd usageinfo

# Run the full Swift Testing suite
swift test

# Build release UsageInfo.app + CLI into ./build/UsageInfo.app
./scripts/build.sh

# Package distributable DMG, ZIP, and SHA256SUMS.txt
./scripts/package_dmg.sh

# Install locally and launch
cp -R build/UsageInfo.app /Applications/
open /Applications/UsageInfo.app
```

---

## 🔒 Privacy & Security Architecture

- **Local-First Storage:** Snapshots, settings, and SQLite databases live exclusively in `~/Library/Application Support/UsageInfo/` and `~/.config/usageinfo/`.
- **Zero Telemetry:** No third-party SDKs, no crash reporters, no analytics beacons, and zero outbound requests to any UsageInfo server.
- **macOS Keychain Integration:** Optional API keys (such as OpenRouter) are stored strictly in your local macOS Keychain (`com.usageinfo.secrets`), never in plaintext config files.
- **Read-Only Local Inspection:** Local session logs (`~/.claude`, `~/.codex`) and editor state databases are read non-destructively without modifying your coding tools.

---

## 🤝 Contributing

Contributions, provider adapters, and bug reports are welcome! Please read [**CONTRIBUTING.md**](CONTRIBUTING.md) for architecture details, custom provider schemas, and pull request guidelines.

---

## 📄 License

Released under the [**MIT License**](LICENSE). Copyright © 2026 Suriyanarayanan R Srinivasan.
