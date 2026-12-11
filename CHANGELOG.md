# Changelog

## 1.1.1

- Combine Quick Memo and Todos in one edge panel with photo attachments, memo-to-todo conversion, and review of proposed task changes.
- Show proofreading edits inline and add searchable clipboard cards with keyboard and click actions.
- Add a five-action capture palette and improve scrolling capture, previews, floating pins, and image editing.
- Add fractional window layouts, display moves, timed keep-awake controls, optional shared-folder settings, and a local feedback draft.

## 1.0.1

- Reduce the bundled ChatGPT Web payload by excluding unreachable packages and unused development/type/source distributions; retain the original tokenizer WASM, browser runtime assets, locales and complete notices.
- Apply the same runtime selection to fresh and prebuilt packaging, with packaged offline regressions for tokenization, Markdown conversion, deferred WebP assets and non-destructive CDP disconnect.
- Include the English and Korean READMEs in the source archive.

## 1.0.0

- Local capture, OCR, scrolling capture, image editing, searchable history, language study, and edge-access todos.
- Universal Apple Silicon/Intel app archive and a standard drag-to-Applications disk image.
- Production runtime bundles omit dependency development-test fixtures while retaining runtime code and legal notices.
- Reproducible native and ChatGPT Web build scripts, with 28 interface languages.
- Correct OAuth callback validation and token-request encoding, with selected OpenAI Codex code pinned to `0a944f8ce2b46f27890d5aa1c2b44917211b1fb8` and its Apache-2.0 license and notice included.
- Device-code sign-in respects the provider's polling interval, rejects malformed intervals, and stops polling when its deadline expires.
- Includes selected `codex-chatgpt-web` 6.1.17 source pinned to `860fa576eb47d9e20d7d8289235bfea94392d2fd`, with upstream and third-party notices preserved.