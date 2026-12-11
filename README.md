# Biscuit: It's just an FULL open-source version of [cracker.im](https://cracker.im). Or even better. Or maybe with no API usage at all.

**English** | [한국어](README.ko.md)

Biscuit is a macOS menu-bar app for capturing text and images, translating, studying languages, and keeping a small to-do list at the edge of your screen. Local features are free, with no app subscription or paid feature lock. Text history and image retention are unlimited by default; you can set an image limit yourself.

## What's new in 1.1.1

- **Quick Memo and Todos:** Switch between notes and tasks in one edge panel. Paste or drop a photo into a memo, turn a memo into a task, or review several proposed task changes before applying them together.
- **Proofreading:** Select text and press Option-F to check it with your chosen provider. Review the edits inline, then press Return to replace the selection or Command-C to copy the revision.
- **Clipboard history:** Turn it on in Settings to search and filter text, images, and files. Press Return to paste or Command-Return to copy an item. Pasting into another app requires Accessibility permission.
- **Capture and editing:** Open Capture Menu to choose an area, a window, full screen, scrolling capture, or an image to edit. Open a capture in a centered preview, pin it in a floating window, or pick a color from the screen while editing.
- **Window and power controls:** Size windows to half, two-thirds, or one-third of the screen, or move them to another display. Keep your Mac awake for 15 minutes, 30 minutes, or an hour.
- **Settings and feedback:** Share shortcuts and other portable preferences through a folder you choose. Save a feedback draft as a text file or share it from the app.

[Changelog](CHANGELOG.md#111) · [Build 1.1.1 from source](#build-from-source)

## Install

Version 1.1.1 is available from source. The [latest downloadable release](https://github.com/jsal-afk/biscuit/releases/latest) is v1.0.1.

Just ask your agent to install Biscuit with [this link](https://github.com/jsal-afk/biscuit). Please.

### For a manual installation (If you really want to)

Download the macOS universal app archive from [Releases](https://github.com/jsal-afk/biscuit/releases/latest), unzip it, and move `biscuit.app` to Applications. Open the app and allow screen recording when you first use capture. If macOS asks you to reopen Biscuit after granting permission, do so.

Biscuit supports macOS 14 or later on Apple Silicon and Intel. Apple On-Device Translation requires macOS 15 or later and a supported language pair. Current builds are ad-hoc signed rather than Apple-notarized; source build instructions are below.

## Capture and edit

Capture an area as text or an image, or stitch overlapping views into a long scrolling capture. OCR runs locally with Apple Vision, and table-shaped text can be copied as spreadsheet-ready TSV.

The image editor includes crop, arrows, lines, shapes, text, highlights, redaction, and pixelation. Keep the original, reopen an edit, then copy or export the result. The corner image shelf supports hover preview and dragging a file into another app.

![Biscuit image editor with a selected pixelation region](docs/images/image-editor.png)

## Translate and study

Choose a provider and languages, then press **Translate** or **Explain**. You can copy the original, the result, or both. Language study includes editable vocabulary and notes, a searchable notebook, and Markdown export.

- **Apple On-Device Translation** processes supported translations on your Mac. macOS may need to download a language pack first.
- **ChatGPT subscription** supports browser sign-in with Biscuit’s own session stored in macOS Keychain and reused after restarting the app. You can also connect an existing Codex session; Codex manages renewal for that separate connection.
- **ChatGPT Web** uses your ChatGPT chat allowance rather than Codex quota or metered API-key billing. Your plan and model limits still apply. With your confirmation, Biscuit downloads and verifies a separate Electron runtime and keeps its own browser profile.
- **Claude** has separate native account and provider settings.

Local capture, OCR, history, editing, and todos work without an AI account. Provider access depends on your account and the service's available models. Biscuit does not silently switch providers or fall back to a paid API key.

![English-to-Korean translation using Apple On-Device Translation](docs/images/translation.png)

![A language lesson with vocabulary and notes fields](docs/images/language-learning.png)

## Find it again

Search text and image OCR in History, re-copy an earlier result, or export one item or the whole library. Image retention defaults to **Keep all**. Applying a smaller limit asks before deleting older managed images.

The Todos and Memos panel opens with a shortcut or when you rest the pointer at the right screen edge. Add dates, star important tasks, and keep the panel on top when you need it.

## Shortcuts and settings

| Default shortcut | Action |
| --- | --- |
| Option-C | Capture text |
| Option-T | Capture for translation |
| Option-L | Capture for language study |
| Option-D | Quick Memo |
| Option-Shift-D | Todos |
| Option-F | Proofread Selection |
| Option-S | Scrolling image capture |
| Command-Shift-3 | Capture Menu |
| Command-Shift-4 | Image capture |
| Command-Shift-V | Clipboard History (when enabled) |
| Control-Option-A | Arrange Window |
| Control-Command-A | Lock Screen |

Existing Todos shortcuts are preserved. If you already use Option-D for Todos and haven't set a Quick Memo shortcut, Quick Memo uses Option-Shift-D. The capture shortcuts can conflict with macOS Screenshot; open Capture Menu from the menu bar or assign another shortcut in Settings. Settings also include OCR options, 28 interface languages, image-shelf behavior, and optional update checks. Automatic update checks are off by default.

## Privacy

History, images, todos, memos, and study notes are stored locally in `~/Library/Application Support/biscuit/`. OCR stays on the Mac. Optional AI image titles are off by default and send recognized text, not image bytes. The ChatGPT Web profile is separate from your personal browser and is excluded from library exports. Biscuit has no analytics. Clipboard recording is off by default and stays on the Mac when enabled. See [Privacy](PRIVACY.md) for what is sent to your chosen provider when using translation, proofreading, or task proposals.

## Build from source

Install Apple's Command Line Tools and supply Bun 1.4.0 for the ChatGPT Web build. The native app uses Swift, AppKit, and macOS frameworks; users do not need Bun, Node, Python, or a development agent to run the built app.

```sh
./scripts/build.sh
open build/biscuit.app
```

The build produces a universal arm64/x86_64 app. Set `BUN_EXECUTABLE` if Bun is not on your path. The current build uses the macOS 26 SDK and Swift 6.2 toolchain.

## Credits and license

Thanks to [miuuyy/codex-chatgpt-web](https://github.com/miuuyy/codex-chatgpt-web) for the ChatGPT Web integration.

Original Biscuit code is [MIT-licensed](LICENSE). Selected OpenAI OAuth code is adapted from [OpenAI Codex](https://github.com/openai/codex) under Apache-2.0; its [license](Resources/Notices/OpenAICodex/LICENSE), [notice](Resources/Notices/OpenAICodex/NOTICE), and [source pin](Resources/Notices/OpenAICodex/SOURCE-PIN.txt) are included. The optional Electron runtime carries its own licenses.
