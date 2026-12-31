> **Unofficial Fork Notice**
>
> This repository is an unofficial personal fork of [TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount),
> based on v4.2.0 (`0adafd9b`) with a reimbursement module and sync/data-integrity fixes.
> In-app update checks and release downloads point to this repository. Licensed under [LICENSE](LICENSE)
> (BeeCount Software License v1.0); original copyright belongs to sunxiao (TNT-Likely).
> Official repository: https://github.com/TNT-Likely/BeeCount
>
> The project introduction, feature descriptions and screenshots below are kept from the upstream README; downloads, updates and feedback are handled by this repository. **Modified APKs are published in [this repository's Releases](https://github.com/mohanli1/beecount-fork/releases/latest).** See [Changes from upstream](#changes-from-upstream) below.

# BeeCount &nbsp; [中文](README.md)

<div align="center">

![GitHub stars](https://img.shields.io/github/stars/mohanli1/beecount-fork?style=social)
![License](https://img.shields.io/badge/license-Business%20Source%20License-orange.svg)
![Release](https://img.shields.io/github/v/release/mohanli1/beecount-fork?label=release&color=green)
![Downloads](https://img.shields.io/github/downloads/mohanli1/beecount-fork/total?color=blue)
![Last commit](https://img.shields.io/github/last-commit/mohanli1/beecount-fork)
![Flutter](https://img.shields.io/badge/Flutter-3.27%2B-02569B?logo=flutter)

**Your Data, Your Control — Open Source Accounting App**

Sync via BeeCount Cloud (self-hosted) / iCloud / Supabase / WebDAV / S3

<br/>

<a href="https://github.com/mohanli1/beecount-fork/releases/latest">
  <img src="https://img.shields.io/badge/Download%20APK-Releases-2E8B57?style=for-the-badge&logo=android&logoColor=white" alt="Download modified APK" height="64"/>
</a>

<br/>
<br/>

[📦 APK](https://github.com/mohanli1/beecount-fork/releases/latest) · [🐛 Issues](https://github.com/mohanli1/beecount-fork/issues) · [📝 Releases](https://github.com/mohanli1/beecount-fork/releases)

</div>

## Changes from upstream

> See [FORK_NOTES.md](FORK_NOTES.md) for details. Main changes relative to upstream v4.2.0 (`0adafd9b`):

- **Reimbursement module**: transactions can be linked to reimbursement records (early personal change)
- **Sync and data fixes**: sync / data-consistency fixes; plaintext API keys are no longer uploaded to the cloud
- **Self-hosted update source**: in-app update checks, update dialog, download Referer and cloud version hints point to this repository; added a Gitee download mirror (falls back to GitHub automatically)
- **About page**: "Unofficial fork" tag; "Feedback" links to this fork's Issues
- **Payment channels (0.9.35 – 0.9.38)**: new payment-channel field (WeChat Pay / Alipay / UnionPay / Meituan / JD Pay) kept separate from the funding account; AI recognises the channel and payment method, leaving the account empty for manual selection when it cannot be matched; channel breakdown in stats; payment route shown in list and detail views
- **Recording page (0.9.39)**: payment-channel / account icon chain, discount input and "Saved" badge, merged horizontally scrolling tag row
- **AI (0.9.40)**: automatic discount recognition (conservative: only when the source explicitly shows a discount / reduction / subsidy amount), default prompt slimmed from 5203 to 2741 chars, 45 unified account icons, discount preserved on AI cards and save receipts, "Copy latest entry" button on the logs page

---

## 💡 Why BeeCount

A lightweight, open-source, privacy-first **personal finance** and **expense tracking** app.

| Traditional apps | BeeCount |
|---|---|
| ❌ Data on third-party servers, no audit | ✅ **Fully open-source**, code auditable |
| ❌ Privacy may be analyzed and exploited | ✅ **Offline-first** + self-hosted, developer can't access your data |
| ❌ Service shutdown = data loss | ✅ **Data sovereignty**, choose from 5 sync options |
| ❌ Premium features behind paywalls | ✅ **Completely free** (including AI / OCR / voice input) |
| ❌ Ads / financial product recommendations | ✅ **Zero ads / zero tracking / zero data collection** |

> **Platform support**: 🤖 Android 6.0+ (APK from this repository)

---

## 🌟 Core Features

<details>
<summary><b>🤖 AI-Powered</b> — AI assistant / OCR / voice / auto-capture from screenshots</summary>

- **AI Assistant** — Natural language conversation, intent recognition, powered by Zhipu GLM-4
- **OCR Photo Capture** — Dual engines (local TFLite + GLM cloud), recognizes Alipay/WeChat/UnionPay screenshots
- **Voice Input** — Hold to speak, GLM models understand colloquial expressions
- **Auto Capture from Screenshots** — Android accessibility service / iOS Shortcuts back-tap

</details>

<details>
<summary><b>📝 Bookkeeping</b> — multi-ledger / accounts / categories / budgets / recurring / tags / charts / import-export</summary>

- **Multi-ledger** — Separate ledgers for life/work/investment, each with its own currency
- **Multiple accounts** — Cash/card/credit, transfer auto-updates both balances
- **Two-tier categories** — Parent-child hierarchy
- **Budgets** — Total + category budgets, overspending alerts
- **Recurring transactions** — Daily/weekly/monthly/yearly auto-records for fixed income/expenses
- **Tags** — Multi-tag with color labels for flexible filtering
- **Charts** — Monthly reports / category rankings / trends / annual report
- **Import/Export** — CSV (Alipay/WeChat bills) + YAML config

</details>

<details>
<summary><b>🎨 Experience</b> — dark mode / multi-language / home widgets / theming</summary>

- **Dark mode** — Pure black + theme accent borders, OLED-friendly
- **Multi-language** — official Simplified/Traditional Chinese & English, community-contributed Korean and Russian, with localized formatting
- **Home widgets** — 8 types and 14 variants (overview / net assets / quick add / budget / recent / dashboard / Spending Rhythm / Record Bee Trail), dark-mode, multi-language & theme-color aware, [see the full lineup](#home-widgets)
- **Theme customization** — Multiple primary colors

</details>

---

## 📸 Screenshots

Real v4 App screens and workflows captured on isolated simulators with synthetic sample data. One shared showcase is maintained here, without platform duplicates.

### Workflow demos

Type an entry, recognize a receipt or ask your AI assistant. Recorded in the real App, using live models for image recognition and chat.

<div align="center">
  <img src="demo/videos/v4/en/light/01-add-transaction.gif" alt="Add an entry" width="200" />
  <img src="demo/videos/v4/en/light/03-ai-photo-recognition.gif" alt="Record from an image" width="200" />
  <img src="demo/videos/v4/en/light/02-ai-chat.gif" alt="Ask your AI assistant" width="200" />
</div>

<details>
<summary>More workflows and dark mode</summary>

<div align="center">
  <img src="demo/videos/v4/en/light/04-data-analysis.gif" alt="Explore your spending" width="200" />
  <img src="demo/videos/v4/en/light/05-copy-transaction.gif" alt="Copy a transaction" width="200" />
  <img src="demo/videos/v4/en/light/06-import-ledger.gif" alt="Import a ledger" width="200" />
</div>

<div align="center">
  <img src="demo/videos/v4/en/dark/01-add-transaction.gif" alt="Add an entry" width="200" />
  <img src="demo/videos/v4/en/dark/03-ai-photo-recognition.gif" alt="Record from an image" width="200" />
  <img src="demo/videos/v4/en/dark/02-ai-chat.gif" alt="Ask your AI assistant" width="200" />
</div>

<div align="center">
  <img src="demo/videos/v4/en/dark/04-data-analysis.gif" alt="Explore your spending" width="200" />
  <img src="demo/videos/v4/en/dark/05-copy-transaction.gif" alt="Copy a transaction" width="200" />
  <img src="demo/videos/v4/en/dark/06-import-ledger.gif" alt="Import a ledger" width="200" />
</div>


**iOS Shortcuts**: manually run a real shortcut to capture the receipt and record it in the background. This demo is recorded in Chinese.

<div align="center">
  <img src="demo/videos/v4/zh/light/07-ios-shortcut.gif" alt="Real iOS shortcut, manually triggered" width="240" />
</div>

</details>

### App screens

Entries, recording, insights, budgets, accounts and ledgers — a complete everyday workflow.

<div align="center">
  <img src="preview/v4/en/light/01-home.png" alt="Transactions" width="200" />
  <img src="preview/v4/en/light/05-transaction.png" alt="Record" width="200" />
  <img src="preview/v4/en/light/02-analytics.png" alt="Insights" width="200" />
</div>

<div align="center">
  <img src="preview/v4/en/light/06-budgets.png" alt="Budgets" width="200" />
  <img src="preview/v4/en/light/03-accounts.png" alt="Accounts" width="200" />
  <img src="preview/v4/en/light/04-ledgers.png" alt="Ledgers" width="200" />
</div>

<details>
<summary>More screens and dark mode</summary>

<div align="center">
  <img src="preview/v4/en/light/08-tags.png" alt="Colorful tags" width="200" />
  <img src="preview/v4/en/light/10-categories.png" alt="Categories" width="200" />
  <img src="preview/v4/en/light/11-personalization.png" alt="Themes" width="200" />
</div>

<div align="center">
  <img src="preview/v4/en/light/12-search.png" alt="Search" width="200" />
  <img src="preview/v4/en/light/09-cloud.png" alt="Cloud" width="200" />
  <img src="preview/v4/en/light/07-mine.png" alt="Tools" width="200" />
</div>

<div align="center">
  <img src="preview/v4/en/dark/01-home.png" alt="Transactions" width="200" />
  <img src="preview/v4/en/dark/05-transaction.png" alt="Record" width="200" />
  <img src="preview/v4/en/dark/02-analytics.png" alt="Insights" width="200" />
</div>

<div align="center">
  <img src="preview/v4/en/dark/06-budgets.png" alt="Budgets" width="200" />
  <img src="preview/v4/en/dark/03-accounts.png" alt="Accounts" width="200" />
  <img src="preview/v4/en/dark/04-ledgers.png" alt="Ledgers" width="200" />
</div>

</details>

### Home Widgets

8 content types and 14 variants — check your books and add records right from the home screen:

<details>
<summary>View the widget lineup (8 types, 14 variants)</summary>

<div align="center">
  <img src="demo/widgets/widgets-showcase-en.png" alt="Home widget lineup: overview / net assets / quick add / budget / recent transactions / dashboard / Spending Rhythm / Record Bee Trail" width="820" />
</div>

</details>

---

## ☁️ Sync Options

BeeCount offers 5 sync options. Your data, your control. **See [docs/cloud-setup_EN.md](docs/cloud-setup_EN.md) for full setup guides.**

| Option | Best For | Highlights |
|---|---|---|
| **BeeCount Cloud** | Real-time multi-device + self-hosted + multi-user co-write | One-click Docker, sub-second sync, built-in Web, multi-user, **shared ledgers** |
| **iCloud** | iOS-only users | Zero config, native integration |
| **Supabase** | Cross-platform without NAS | Generous free tier, easy setup |
| **WebDAV** | NAS users | Local data, Synology/UGREEN/Nextcloud |
| **S3 protocol** | Flexible cloud storage | Cloudflare R2/AWS S3/MinIO, large free tier |

> 🔐 **Why self-host?** Privacy first, cost control, data security, fully open-source. All sync code is auditable.

---

## 🛠️ Development

<details>
<summary>Tech stack + quick start</summary>

### Tech Stack

- **Flutter 3.27+** · Cross-platform UI framework
- **Riverpod** · State management
- **Drift (SQLite)** · Local database ORM
- **Supabase / Self-hosted BeeCount Cloud / WebDAV / S3** · Multi-option cloud sync

### Quick Start

```bash
# Install dependencies
flutter pub get

# Code generation
dart run build_runner build --delete-conflicting-outputs

# Run app
flutter run --flavor dev

# Build release
flutter build apk --flavor prod --release
```

See [docs/contributing/CONTRIBUTING.md](docs/contributing/CONTRIBUTING.md) for development conventions.

</details>

---

## 🤝 Contributing

<details>
<summary>Issues and suggestions are welcome</summary>

- 🐛 **Bug reports**: Search existing [Issues](https://github.com/mohanli1/beecount-fork/issues) first, then [open a report](https://github.com/mohanli1/beecount-fork/issues/new) with the app version, device details, and reproduction steps.
- 💡 **Feature ideas**: Share use cases and proposals in [Issues](https://github.com/mohanli1/beecount-fork/issues).
- 💻 **Code**: Fork [this repository](https://github.com/mohanli1/beecount-fork), create a focused branch, implement and test your change, then open a Pull Request.

**Before opening a PR:**
- Keep each PR focused on one issue or improvement, and explain its motivation and scope.
- Add or update tests where appropriate. Include screenshots or recordings for UI changes.
- Never commit real bills, personal financial data, credentials, tokens, or other private information.
- Follow the Conventional Commits format for commit messages and PR titles.

**Quick start**: Fork → create a `feature/*` or `fix/*` branch → implement and test → commit → open a PR.

See the [contributing guide](docs/contributing/CONTRIBUTING.md) for the full workflow, development setup, coding conventions, and PR template.

> For upstream features and issues, please use the upstream repository ([TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount)); this repository only maintains the fork's changes.

</details>

## 💬 FAQ

<details>
<summary>Common questions</summary>

**Q: Can I use it without configuring cloud services?**
A: Absolutely! The app uses local storage by default. All features work normally. You can export CSV for backup anytime.

**Q: Which sync option should I pick?**
A:
- iOS single device → **iCloud** (zero config)
- Cross-platform + real-time multi-device → **BeeCount Cloud** (self-hosted, recommended)
- Cross-platform without NAS → **Supabase / S3**
- Have a NAS → **WebDAV**

**Q: How is data security ensured?**
A: Use your own server / Storage / Bucket. WebDAV and S3 should use HTTPS. BeeCount Cloud backups are AES-256 encrypted by default.

For more details, see [docs/cloud-setup_EN.md](docs/cloud-setup_EN.md) or [Issues](https://github.com/mohanli1/beecount-fork/issues).

</details>

---

## 📄 License

This project uses the **Business Source License (BSL)**.

| Use Case | License |
|---|---|
| ✅ **Personal / learning / open-source contribution** | Completely free |
| ❌ **Commercial use** | Requires paid license |

<details>
<summary>What counts as commercial use</summary>

- Providing this software as a commercial product or service to customers
- Using it in a for-profit organization
- Building commercial products on top of this software
- Offering paid cloud services based on this software

For commercial licensing pricing and process, see [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md) or contact **sunxiaoyes@outlook.com**. See [LICENSE_EN](LICENSE_EN) for details.

</details>

---

## 🙏 Acknowledgments

Thanks to the original author sunxiao ([TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount)) and everyone who has contributed code, suggestions, or feedback to the upstream project.

This repository is an unofficial personal fork. For questions or suggestions, please raise an [Issue](https://github.com/mohanli1/beecount-fork/issues) in this repository.

**BeeCount 🐝 — Making accounting simple and secure**
