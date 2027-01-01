# KoK

**AI where you work.** Select text, point to an image, or copy a screenshot. Hold **Fn** on Mac or enable **Right Ctrl** on Windows to tell KoK what to do with it.

[Download KoK 7.1 · DMG 11.1 MB](https://api.openvoice.top/updates/downloads/KoK-7.1.dmg) · [GitHub mirror](https://github.com/kakarorkaka/KOK/releases/tag/v7.1) · [Windows x64 installer](https://github.com/kakarorkaka/KOK/releases/download/v7.1/KoK-7.1-Setup-x64.exe) · [简体中文](README.md)

<img src="website/assets/translation.png" width="480" alt="Selected text and its translation in KoK">

[Watch image questions (8s, silent)](website/assets/point-70.mp4) · [Windows guide](windows/README.md)

**New in 7.1**  Dictation handles spoken corrections more reliably and can clean up common short replies locally. [Release notes in Chinese](docs/release-notes-7.1.md)

## Get started

On Windows 10 version 2004 or later (x64), download the installer or extract the [portable ZIP](https://github.com/kakarorkaka/KOK/releases/download/v7.1/KoK-Windows-x64.zip). Windows packages are unsigned. Verify the SHA-256 checksums on the release page before opening them. Press **Ctrl+2** to translate or **Ctrl+3** to ask a question.

On macOS 15.7 or later (Intel or Apple silicon), open the DMG and drag KoK to Applications. Launch it from there. The interface is in Chinese.

Select text in Notes and press **⌘2**. Allow Accessibility access when prompted and try again. When the replace action is available, press **⌘↩** to replace an editable selection with the translation.

- **⌘3** opens a question. Hold to speak with selected text as context.
- **Fn** starts dictation. Press again to insert the transcript.
- Copy a screenshot and press **⌘3** to attach it once. You can also select a region directly in the question panel. Existing screenshot shortcuts remain available under Advanced.

The built-in service includes a daily allowance. To use a different provider, open Settings (设置) from the menu bar. Requests may include selected text, glossary terms, attached images and conversation context. Speech recognition is configured separately. [Data handling (Chinese)](docs/privacy.md)

[Build and contribute](CONTRIBUTING.md) · [Report a bug](https://github.com/kakarorkaka/KOK/issues/new/choose) · [Security](SECURITY.md) · [MIT](LICENSE)
