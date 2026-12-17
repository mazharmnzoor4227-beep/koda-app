<p align="center">
  <img src="app/assets/whale/panda.png" alt="KODA panda" width="120">
</p>

<h1 align="center">KODA</h1>

<p align="center">
  <b>Your AI coding &amp; phone agent, in your pocket.</b><br>
  by <b>Mazhar Ansari</b> · Karachi, Pakistan
</p>

<p align="center">
  <a href="https://github.com/mazharmnzoor4227-beep/koda-app/releases/latest"><img alt="Download" src="https://img.shields.io/badge/Download-Latest%20Release-111111?style=for-the-badge&logo=github&logoColor=white"></a>
  <a href="LICENSE"><img alt="License AGPL-3.0" src="https://img.shields.io/badge/License-AGPL--3.0-111111?style=for-the-badge"></a>
  <img alt="Android" src="https://img.shields.io/badge/Android-arm64-111111?style=for-the-badge&logo=android&logoColor=white">
</p>

---

## What is KODA?

KODA is an Android AI agent app that puts a full coding and phone assistant on
your phone. Bring your own API key, talk or type, and let the agent work —
answer questions, write and run code, control your phone, and connect to the
coding agents you already use.

## Features

- **AI chat with your own keys** — one-tap presets for **Google Gemini, Groq,
  OpenRouter, DeepSeek and OpenAI**, plus any OpenAI-compatible endpoint.
  Free-tier friendly: start with a free Gemini or Groq key.
- **Live voice call** — real-time spoken conversation with the agent in
  Urdu, Hindi or English, with a calm animated call screen. Ask it to do
  things on your phone while you talk.
- **Phone control** — the agent can open apps, read the screen, tap, type and
  scroll for you, with strict safety rules: banking and wallet apps
  (Easypaisa, JazzCash, SadaPay, NayaPay and major Pakistani banks) are
  blocked, and messaging actions always ask for confirmation first.
- **Coding agents** — connect external coding agents over ACP, including
  **Antigravity CLI, Claude Code and Codex**, and drive them from your phone.
- **KODA Panda** — a small animated panda companion that sits on your message
  box, reacts while the agent thinks, types and finishes, and can float over
  other apps.
- **Read-aloud & dictation** — hear replies in a natural voice and dictate
  messages in Urdu (ur-PK) or English.
- **In-app updates** — new versions arrive inside the app from GitHub
  Releases; install over the old version, your data stays.
- **English UI, Pakistan-ready** — clean English interface, local safety
  rules, works well on mid-range phones.

## Download

Get the latest APK from
[GitHub Releases](https://github.com/mazharmnzoor4227-beep/koda-app/releases/latest)
(`koda-<version>-arm64.apk`), install it over any previous version, then add
your free Gemini or Groq API key in **Settings → Providers**.

## Build from source

Requirements: Flutter 3.47+, JDK 17, Android SDK (NDK 28.2.13676358).

```bash
git clone https://github.com/mazharmnzoor4227-beep/koda-app.git
cd koda-app/app
flutter pub get --enforce-lockfile
cd .. && python3 tool/l10n_merge.py --no-gen && cd app && flutter gen-l10n
flutter build apk --release --target-platform android-arm64
```

Release builds are produced by GitHub Actions
(`.github/workflows/koda-apk.yml`) and published to GitHub Releases with
SHA-256 checksums.

## Tech stack

Flutter + native Android (Kotlin), on-device agent runtime, ACP for external
coding agents, Gemini Live for voice calls, Accessibility + Shizuku channels
for phone control.

## License & attribution

KODA is free software under the [AGPL-3.0](LICENSE). It is based on the
open-source [dsh-Go](https://github.com/ccch1mneyyy/dsh-Go) project — thank
you to its authors. KODA's branding, panda companion, provider presets,
phone-control safety rules and voice experience are by Mazhar Ansari.
Third-party components are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); brand-asset terms are in
[ASSETS.md](ASSETS.md).

## Contact

- GitHub: [@mazharmnzoor4227-beep](https://github.com/mazharmnzoor4227-beep)
- Instagram: [@mazhar_ansari34](https://instagram.com/mazhar_ansari34)
