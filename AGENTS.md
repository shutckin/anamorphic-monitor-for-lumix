# AGENTS.md

Anamorphic Monitor for Lumix: an unofficial iPhone monitor app (SwiftUI + Metal + ImageCaptureCore) for the Panasonic Lumix S1R II over USB PTP.

- **To install the app on a user's iPhone**, follow [INSTALL-WITH-AI.md](INSTALL-WITH-AI.md).
- Sources: `LumixProbe/` (file-system synchronized Xcode group, new files are picked up automatically). Project: `LumixProbe.xcodeproj`, scheme `LumixProbe`.
- Signing lives in `Config/Signing.local.xcconfig` (git-ignored). Never commit a Team ID or personal bundle ID.
- Camera protocol notes: [PANASONIC-CODES.md](PANASONIC-CODES.md). All camera commands go through `PTPCommandQueue` (one command at a time, shared with live view).
- UI rules: no monospaced fonts (use `.monospacedDigit()` for numbers), user-facing text is localized (English + Russian).
