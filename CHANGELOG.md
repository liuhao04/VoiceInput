# Changelog

All notable changes to VoiceInput will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

_Nothing yet._

## [1.1.2] - 2026-09-15

### Fixed
- Recognized text was pasted **twice** in Electron/Chromium apps (Claude Desktop and the like). The app used to write the text through the Accessibility API and then immediately read the value back to check whether it landed. In Chromium that read-back is still stale at 0 ms and only refreshes after ~50 ms, so the write was judged a failure and the text was pasted a second time via Cmd+V. Insertion now happens at most once: the app checks up front that the write can be verified at all, polls the read-back instead of reading it once, and only falls back to the clipboard when it can prove nothing was written.
- Removed the `AXValue` insertion path. It rewrote the whole field from a snapshot that, as the same measurements show, is routinely stale — which could silently drop text the user already had in the field.

## [1.1.1] - 2026-09-03

### Fixed
- Hotkeys no longer stay dead when Accessibility permission is granted *after* the app has launched. The CGEvent tap used to be created exactly once at startup; if permission arrived later the tap silently received no events until the app was restarted. The app now watches the Accessibility permission and rebuilds the tap the moment it is granted, so no restart is needed.
- The event-tap creation log line now reflects the real permission state instead of always printing ✅.

### Added
- Permission status (Accessibility and Microphone) is shown permanently in the menu bar menu and at the top of Settings → 通用, with a one-click shortcut to the relevant System Settings pane. Clicking it also registers the app in the Accessibility list so users no longer have to add it manually.

## [1.1.0] - 2026-09-02

### Added
- Optional AI correction (off by default): after recognition the panel stays open; click 「修正」 to run the text through an LLM. The result replaces the panel content only and is shown as a reviewable diff, never pasted directly.
- Proper-noun dictionary to fix cold-start recognition of private names.
- Filler-word cleanup toggle and recent-input context for correction.
- Recognition history gained a separate 「修正结果」 column.

### Fixed
- `Info.plist` was missing `CFBundlePackageType`, which made Gatekeeper reject the app when installed from the DMG.

## [1.0.2] - 2026-04-29

### Added
- Added recognition history controls in Settings: enable/disable history, switch between iCloud Drive and local-only storage, open the history folder, and clear the current history store.

### Fixed
- Fixed an intermittent `The network connection was lost` error when starting recognition after the app had been idle for a while by retrying pre-ready WebSocket failures while preserving buffered audio.
- Fixed the Python ASR protocol test so it can read the app's local credentials file when environment variables are not set.
- Added retry handling to the Python WebSocket test client to avoid transient connection failures breaking CI.

## [1.0.1] - 2026-04-23

### Added
- Privacy policy at [docs/PRIVACY.md](docs/PRIVACY.md) describing audio handling, credential storage, and the absence of analytics/telemetry
- Menu bar entries: **申请火山引擎凭证…** (opens the Volcano Engine app console) and **隐私政策** (opens the privacy policy)
- Inline helper text in the ASR settings tab linking to the Volcano Engine console and clarifying that hotword table management must be done there

### Changed
- Reworded the hotword documentation in both READMEs: the app forwards the Boosting Table ID, but creating/editing hotwords is done in the Volcano Engine console (no in-app hotword management yet)
- Expanded the "Getting Volcano Engine Credentials" section in both READMEs with explicit steps: register → activate streaming ASR service → create app

### Fixed (previously on main since 1.0.0)
- Build 155: Menu bar icon change no longer triggers unintended recording toggle (replaced direct menu assignment with manual popUp)
- Build 159-166: Hotkey detection improved to prevent false triggers when BetterTouchTool consumes Option+key events
  - Build 166: Switched CGEvent tap from session-level to HID-level (.cghidEventTap), intercepting key events before BTT can consume them
  - Added NSEvent global monitor, HID key state table check, secondsSinceLastEventType check, 50ms delayed confirmation as fallback layers
  - Added BTT synthetic sequence detection (500ms cooldown after release)

### Added (previously on main since 1.0.0)
- Build 160: Recognition history stored to iCloud (~/Library/Mobile Documents/com~apple~CloudDocs/VoiceInput/history/) with monthly JSONL rotation
- Build 160: History viewer window with month/day filtering

## [1.0.0] - 2026-03-18

### Added
- Initial release
- Real-time voice-to-text using Volcano Engine ASR
- Menu bar app with system tray icon
- F5 hotkey to start/stop recording
- Floating panel showing live transcription
- Auto-paste recognized text into active input field
- Editable transcription panel (click to edit, Enter to confirm)
- Multi-display support with cursor-aware positioning
- Audio buffering to prevent missing first words
- Keychain-based credential storage
- Comprehensive logging system
- Automated build and test scripts

### Requirements
- macOS 13.0 or later
- Microphone permission
- Accessibility permission

[Unreleased]: https://github.com/liuhao04/VoiceInput/compare/v1.0.2...HEAD
[1.0.2]: https://github.com/liuhao04/VoiceInput/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/liuhao04/VoiceInput/releases/tag/v1.0.1
[1.0.0]: https://github.com/liuhao04/VoiceInput/releases/tag/v1.0.0-rc1
