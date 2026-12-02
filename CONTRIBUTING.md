# Contributing to UsageInfo

Thanks for helping improve **UsageInfo**!

## Development Setup

Requirements:
- macOS 14.0+ (macOS 26 Tahoe recommended for native `NSGlassEffectView` Liquid Glass rendering)
- Swift 6.0+ / Xcode 16+

```bash
# Run the test suite
swift test

# Build release UsageInfo.app + usageinfo CLI
./scripts/build.sh
```

## Architecture Overview

- `Sources/UsageInfoCore` — Pure Swift library containing:
  - `Models/` — `QuotaSnapshot`, `QuotaWindowGroup`, `UsageInfoSettings`, `StatusBarSource`
  - `Providers/` — Zero-sign-in & opt-in adapters (`ClaudeProvider`, `AntigravityProvider`, `CodexProvider`, `CursorProvider`, `Tier2Providers`, `CustomScriptProvider`)
  - `Analytics/` — Incremental WAL-mode SQLite log indexer (`SQLiteAnalyticsStore`, `IncrementalLogIndexer`, `AnalyticsQueryEngine`, `ModelPricingCatalog`)
  - `Engine/` — `UsageCoordinator`, `AdaptivePoller`, `BurnRateEngine`, `NotificationManager`
- `Sources/UsageInfoApp` — Menu bar AppKit + SwiftUI client (`StatusItemRenderer`, `GlassMenuPanel`, `UsagePopoverView`, `AnalyticsDashboardView`, `SettingsView`, `OnboardingWindowController`, `FloatingWidgetController`)
- `Sources/UsageInfoCLI` — `usageinfo` terminal companion (`limits` & `analytics`)

## Privacy & Security Rules

- Never log, commit, or transmit OAuth tokens, cookies, API keys, or personal local file paths.
- Preserve upstream `fetchedAt` timestamps truthfully when serving cached snapshots or backing off on HTTP `429`.
