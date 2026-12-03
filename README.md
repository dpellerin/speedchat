# SpeedChat

A fast, keyboard-summoned native macOS quick-chat panel built with SwiftUI and AppKit.

Summon a lightweight, distraction-free conversation window from anywhere with **Option + Space**, chat with models on **OpenRouter** from a fast model picker, and dismiss right back to your work.

Zero external dependencies, zero external Swift packages, and no Electron/WebView, Node.js, or CLI runtime wrapper.

---

## Highlights

- **OpenRouter Model Picker**
  - **Zero-CLI Setup**: Add your OpenRouter API key in **Settings (`⌘,`)**—no local CLI binaries or subprocesses required. Without a key configured, the **Panel** still opens with an inline setup prompt and **Open Settings…** button while keeping **History** accessible, then transitions directly to Ready as soon as you save a key.
  - **Curated Open-Weight Defaults**: Ships with **DeepSeek V4.1 Flash**, **Mistral Large 4**, **Qwen 3.8 Flash**, **Kimi K3**, **GLM 5.3 FlashX**, **Gemma 4 26B A4B**, and **DeepSeek V4 Pro**—customizable directly in Settings (`slug` or `slug | Display Name`).
  - **Seamless Mid-Chat Switching**: Switch between OpenRouter models inside the same conversation without losing context.
  - **Beam Follow-Ups**: Preserves Beam's required reasoning metadata privately across turns and app restarts. Older replies without that metadata are supplied as quoted conversation context; reasoning is never shown in chat or forwarded to other models.
  - **Readable Errors**: Failed requests expose a **Details** popover with the HTTP status, available provider diagnostics, selectable text, and **Copy**.
- **On-Demand Web Search**
  - On-demand OpenRouter web search (`plugins: [{ id: "web" }]`) triggered only when current information is needed, with inline Markdown source citations.
- **Native macOS Experience**
  - Compact, draggable, resizable `NSPanel` with semantic light/dark appearance (clean white chat surface in light mode, native contrast in dark mode).
  - Stays on one macOS Space at a time, pulls onto the current Space and active display (including over fullscreen apps) when summoned, restores focus when you return to its Space if it was active before you left, participates in Mission Control, and stays open when it loses focus. Press the global shortcut again when focused—or use Escape / Command-W—to hide it while keeping your draft and conversation ready.
  - Native selectable prose, code blocks with one-click copy, and readable Unicode math normalization.
  - The menu-bar bubble includes **About SpeedChat**, which shows the version, build number, the time the app bundle was built in the local time zone, and the copyright notice from the bundle.

---

## Keyboard Shortcuts

| Shortcut | Action |
| --- | --- |
| **⌥ Space** *(configurable)* | Open, pull to the current Space, or focus the SpeedChat panel; press again while focused to hide it |
| **↵ (Enter)** | Send message |
| **⇧↵ (Shift + Enter)** | Insert newline in composer |
| **⌘N** / **⌃N** | Start a new chat (keeps selected model) |
| **⌘K** | Open or close Conversation History |
| **Esc** | Stop active streaming response, or hide the panel when idle |
| **⌘W** | Hide the panel without interrupting an active response or clearing draft |
| **⌘,** | Open Settings |
| **⌘Q** | Quit SpeedChat |
| **Page Up / Page Down** | Scroll transcript |

---

## Prerequisites

- **macOS 14 (Sonoma)** or newer (Apple Silicon / `arm64`).
- **OpenRouter API key**: An API key from [openrouter.ai](https://openrouter.ai), configured in **SpeedChat Settings (`⌘,`)**. SpeedChat runs as a self-contained macOS app with zero external CLI prerequisites.

---

## Download & Install

### Option 1: Download Prebuilt App (GitHub Releases)

1. Download **`SpeedChat-macos-arm64.zip`** from the latest [GitHub Release](../../releases), unzip it, and drag **`SpeedChat.app`** into **`/Applications`**.
2. Because the prebuilt app is ad-hoc signed rather than notarized with a paid Apple Developer ID, strip macOS's browser quarantine flag once in Terminal before first launch:

```sh
xattr -dr com.apple.quarantine /Applications/SpeedChat.app
open /Applications/SpeedChat.app
```

### Option 2: Build & Install from Source (No Gatekeeper Prompt)

Clone the repository, run the Swift verification suite, build the signed `.app` bundle locally, and install to `/Applications`:

```sh
scripts/test.sh
scripts/build-app.sh
scripts/smoke-ui.sh
scripts/install-app.sh
```

- `scripts/build-app.sh` compiles the release Swift executable, renders the `.icns` app icon natively with AppKit, bundles resources into `dist/SpeedChat.app`, stamps `SpeedChatBuildDate` in Info.plist with the UTC build time, and applies an ad-hoc code signature for local personal use. A launch without that key (for example an unpackaged `swift run`) shows a development build instead of a placeholder date.
- `scripts/install-app.sh` validates the bundle signature and identifier (`local.speedchat`), stages the update, gracefully quits any running instance, retains a rollback copy (`SpeedChat.previous.app`), installs `/Applications/SpeedChat.app`, and launches it without altering your saved chats, preferences, or login items.
- `scripts/package-release.sh` builds and packages `dist/SpeedChat-macos-arm64.zip` (with SHA-256 checksum) for attaching to a GitHub Release. Packaging uses `scripts/build-app.sh`, so the zip includes the same build timestamp, and it stops if that timestamp is missing.

To run directly from the checkout without installing to `/Applications`:

```sh
open dist/SpeedChat.app
```

---

## Configuring OpenRouter

1. Open SpeedChat (**⌥Space**) and click **Open Settings…** in the setup prompt, press **⌘,**, or click the menu-bar bubble icon → **Settings…**.
2. Paste your OpenRouter API key (`sk-or-v1-...`) using **⌘V** or the **Paste** button. Saving a key transitions the panel directly to Ready without restarting.
3. Customize the model catalog if desired:
   - Add any OpenRouter model slug (`provider/model-name` or `provider/model-name | Custom Name`).
   - Remove models you don't use with **×**, or click **Reset Defaults** at any time.
4. Pick any model from the header model picker.

---

## Privacy & Security Boundary

- **HTTP-Only Chat & Web Search Scope**: SpeedChat communicates directly with OpenRouter over HTTPS with no local CLI subprocesses, shell execution, local file tools, MCP servers, plugins, skills, or browser automation.
- **Private Local Storage**:
  - Conversation state and OpenRouter configuration are stored in `~/Library/Application Support/SpeedChat/` (`state.json` and `openrouter.json`) with directory mode `0700` and file mode `0600`.
- **Safe Rendering & Links**: Assistant replies render as native SwiftUI text/attributed strings (never HTML/WebView). All clicked links are validated at the native boundary (`LinkPolicy`), permitting only well-formed `http`/`https` URLs without embedded credentials or control characters. Clipboard actions use `NSPasteboard` directly.

To remove local state after quitting:

```sh
rm -rf "$HOME/Library/Application Support/SpeedChat"
```

---

## Testing & Verification

```sh
# Run the full Swift Testing suite (ChatCore + NativeBridge)
scripts/test.sh

# Run the native UI fixture smoke test (generates docs/ui-smoke/report.json)
scripts/smoke-ui.sh
```

See [docs/verification.md](docs/verification.md) for detailed test coverage and verification notes.

See the [repo guide](docs/agents/repo-guide.md) for source entry points and request flow.

---

## Attribution & License

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party software notices.

Licensed under the [MIT License](LICENSE). Copyright (c) 2026 Dana Pellerin.
