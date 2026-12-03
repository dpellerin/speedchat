# Verification & Test Coverage

## Test Suite Summary

SpeedChat is verified through two automated native layers:

1. **Swift Testing Suite** — `scripts/test.sh`
   - **Saved History & Legacy Cleanup**: Verifies local **Saved conversation** persistence, **History** browsing, search, retention policies, and deletion, plus automatic startup cleanup of legacy non-OpenRouter or empty conversations (along with their local attachment folders) while preserving OpenRouter conversations and stripping legacy Codex fields on save.
   - **Beam Reasoning Continuity**: Replays private reasoning across follow-ups and restarts, keeps it out of visible responses and non-Beam models, and supplies legacy/mixed-model history as quoted context rather than fabricating reasoning or disabling provider validation.
   - **OpenRouter Error Diagnostics**: Retains HTTP status, provider name, nested upstream error messages, and typed error metadata for HTTP and SSE errors without rewriting them into Codex-specific messages.
   - **Model Catalog & Defaults**: Loads configured OpenRouter models and curated open-weight defaults (`deepseek/deepseek-v4.1-flash`, `mistralai/mistral-large-4-0`, `qwen/qwen3.8-flash`, `moonshotai/kimi-k3`, `z-ai/glm-5.3-flashx`, `google/gemma-4-26b-a4b-it`, `deepseek/deepseek-v4-pro-0813`).
   - **OpenRouter Streaming, Stop & Web Search**: Verifies native `URLSession` SSE delta streaming via stubbed `OpenRouterFetch`, on-demand `web_search` tool invocation triggering `plugins: [{ id: "web", max_results: 5 }]`, citation link formatting, mid-chat model switching with preserved conversation context, **Stop** preserving submitted user messages and partial replies, and clean teardown on app quit.
   - **Session Lifecycle & Safety**: Tests send/new-chat/model-selection busy gating, unconfigured setup state (Send disabled, **History** accessible, direct transition to Ready on config reload), early interrupt latching, and first-message-derived conversation naming.
   - **Markdown, Citations & Math Normalization**: Protects fenced and inline code blocks before normalizing citation markers and LaTeX math to readable Unicode; flushes unclosed streaming links across newlines without stalling.
   - **State Isolation & Link Policy**: Confirms `0600` file permissions on `state.json` and `openrouter.json` under `~/Library/Application Support/SpeedChat/` (`0700` directory), `SPEEDCHAT_STATE_DIR` test isolation, and `LinkPolicy` validation (allowing only `http`/`https` URLs with a valid host and no credentials or control characters).
   - **Session & Keyboard State Machine**: Verifies `ChatSession` busy gating, `.unconfigured` / `.ready` transitions, `modelsUpdated` hot-reloading, and `KeyboardPolicy` (`↵` send, `⇧↵` newline, `Esc` stop/dismiss, `⌘W` dismiss without interrupting active streams, `⌘N`/`⌃N` new chat, `Page Up`/`Page Down`).
   - **Bridge & Preferences Integration**: Tests in-process `BridgeProcess` startup, unconfigured-to-ready config reload, cooperative close timing, and `Preferences` OpenRouter configuration and History retention persistence with `0600` permissions.
   - **Window & Space Coordination**: Tests `WindowCoordinator` through its single AppKit/WindowServer boundary (`WindowWorkspace`) for single-Space collection behavior (`.moveToActiveSpace`, `.managed`, `.fullScreenAuxiliary`, without `.canJoinAllSpaces`), all four smart-toggle global shortcut states (open when hidden, pull from another desktop or fullscreen Space without Space-bounce or hide, raise when unfocused on the current Space, hide when frontmost and focused including a clicked `.nonactivatingPanel`), non-toggling menu bar **Show SpeedChat** and **New Chat** actions, preservation of the **Draft** and any **Active turn** on hide or pull, Space-return focus restoration across macOS resign/space-change notification orderings, slow Mission Control or trackpad swipes without another app activating, WindowServer app-activation commit races, and intermediate Space visits, non-restoration when another app or secondary window owned the Space or after hiding or pulling the **Panel** elsewhere, background **Active turn** completion never stealing focus or switching Spaces, secondary window (**Settings** and **About**) single-Space behavior and isolation without dragging the **Panel** or switching Spaces, and multi-display **Panel** relocation (detaching visible **Panel** across displays including onto another display's fullscreen Space, preserving size, clamping oversized/offscreen/disconnected frames within destination `visibleFrame`, and leaving same-display saved frames untouched).
   - **About Panel**: Formats the menu-bar About window from `CFBundleDisplayName` / `CFBundleName`, `CFBundleShortVersionString`, `CFBundleVersion`, the build-time `SpeedChatBuildDate`, and `NSHumanReadableCopyright`. The plist stamp stays a UTC ISO-8601 instant. The window shows it with the locale’s medium date and short time in `TimeZone.current`, plus that zone’s abbreviation. Tests inject the zone and locale. Missing version or date stays a development label; an unreadable date says the build date is unavailable. A missing copyright line is omitted. The status-menu titles and key equivalents, including the unchanged Settings, New Chat, History, and Quit shortcuts, are locked by the same suite.

2. **Native UI Fixture Smoke** — `scripts/smoke-ui.sh`
   - **New Chat Transcript Reset**: Rebuilds the scroll container whenever a conversation loads. The focused run passes 24 checks, including five resets from a scrolled conversation at 580-point width and replies arriving while hidden. Run `dist/SpeedChat.app/Contents/MacOS/SpeedChat --ui-smoke --new-chat-smoke --smoke-output /tmp/speedchat-new-chat` after building.
   - Opens error details through fixture-window mouse events, verifies the chat stays visible, and reads back the complete selectable error message from the popover. Saves error-footer and popover screenshots; this does not require desktop accessibility permission.
   - Launches `dist/SpeedChat.app` in fixture mode (`--ui-smoke`) and verifies:
     - Automatic focus of the editable `ComposerTextView` on panel open before backend readiness.
     - Unconfigured empty **Panel** inline setup prompt with working **Open Settings…** button, direct transition to Ready on config reload, flattened OpenRouter model picker with the **Selected model** in the header, and in-place **History** browsing while unconfigured.
     - Accessory activation policy (no Dock icon), compact draggable header, normal window level, resizability, and single-Space (`moveToActiveSpace`, `managed`, `fullScreenAuxiliary`, without `canJoinAllSpaces`) behavior flags.
     - Panel stays open when another window takes focus, menu bar **Show SpeedChat** keeps a focused panel open, smart-toggle hides and reopens with composer focus, and warm bridge reuse on reopen.
     - `Shift + Enter` newline insertion, `Enter` single-request dispatch, busy gating during streaming, `Stop` interrupt dispatch, and post-completion `New Chat`.
     - Pointing-hand cursor configuration (`NSCursor.pointingHand`) and validated URL attachment on rendered prose links.
     - Pixel-based link hover alignment against actual SwiftUI-rendered glyphs after multiple paragraphs, plus single-line, wrapped, and heading links at panel widths of 580 and 790 points. The regression caught TextKit line-height drift and mismatched heading font/padding; it does not synthesize a physical mouse click or open a browser.
     - Native clipboard copy (`NSPasteboard`, preserving/restoring user clipboard contents) and rejection of unsafe file URLs.
     - Non-scrolling Settings window fitting content cleanly, single-Space (`moveToActiveSpace`, without `canJoinAllSpaces`) collection behavior, and `Edit → Paste` (`⌘V`) menu wiring.
     - About window opens with single-Space (`moveToActiveSpace`, without `canJoinAllSpaces`) collection behavior and the running bundle's version, build number, `SpeedChatBuildDate` stamp, and `NSHumanReadableCopyright`.

## Continuous Verification and CodeQL

The [CodeQL workflow](../.github/workflows/codeql.yml) runs on pull requests to
`main`, pushes to `main`, a weekly schedule, and manual dispatch. It uses the
standard `macos-15` Apple Silicon runner (included for this public repository),
with Xcode 16.4 selected explicitly. Actions are pinned to release commit SHAs.

The initial default-setup [run 42386781519](https://github.com/dpellerin/speedchat/actions/runs/42386781519)
failed before analysis: Apple Swift 6.3.3 from Xcode 26.6 crashed during IR
generation of `Sources/SpeedChat/Settings.swift` with `SmallVector unable to
grow`. The failed analysis had zero rules; it did not establish security coverage.
Advanced setup makes the toolchain and build explicit rather than silently
following `macos-latest`. [PR run 42388973184](https://github.com/dpellerin/speedchat/actions/runs/42388973184)
also reproduced the same crash without CodeQL tracing on Swift 6.1.2 / Xcode
16.4. This ruled out CodeQL tracing or the newest compiler alone as the cause.
The failing IR symbol was the actor-isolated `Bool` method-reference thunk for
the launch-at-login binding. Passing an explicit closure to `Binding` avoids
that thunk without changing the login setting's behavior. Compiling the complete
app in the native test job is the regression gate; the pre-fix job fails before
any tests execute.

- **Native tests and app package** runs the complete `scripts/test.sh` suite,
  builds and ad-hoc signs the release `.app` through `scripts/package-release.sh`,
  and launches the real built executable with the existing `--new-chat-smoke`
  fixture. This focused fixture deliberately does not claim the full UI smoke's
  known provider-error-popover checks pass (see the UI notes above). The fixture
  reports and packaged ZIP are retained as short-lived Actions artifacts. The
  workflow does not install the app or publish/update a GitHub Release.
- **Swift security analysis** initializes CodeQL in `manual` mode, compiles the
  complete `SpeedChat` executable and `ChatCore` library for `arm64` in release
  mode using a fresh `.build/codeql` path, then runs `security-extended` queries
  and uploads results. No application files are excluded, build failures are not
  ignored, and no precompiled build cache bypasses extraction. Only this job has
  `security-events: write`; repository contents remain read-only.

When updating the toolchain, require both jobs to pass and confirm the newest
`main` analysis has no error and a nonzero `rules_count` in the code-scanning
API. Do not re-enable default setup alongside this advanced workflow. GitHub
supports manual [`swift build` extraction](https://docs.github.com/en/code-security/reference/code-scanning/codeql/build-options-for-compiled-languages#customizing-swift-compilation-in-a-codeql-analysis-workflow).

## Live Beam Verification

The native OpenRouter client was exercised with generic diagnostic prompts using a real configured account: a first turn returned `READY.`, a follow-up with preserved reasoning returned `ORCHARD.`, and continuation of the same visible history without old reasoning returned `ORCHARD` via quoted-context migration. The user's existing conversation was not resent for these diagnostics. Restart persistence and model-switch isolation are covered by automated tests, not a live account restart test.

## Scope & Manual Verification Notes

- Ad-hoc code signing (`codesign --sign -`) is used for local personal installation; public binary distribution outside source builds would require Apple Developer ID signing and notarization.
- Physical global hotkey delivery (`⌥Space`), real WindowServer Space transitions (leaving the **Panel** on Space A when switching to Space B, pulling to Space B or over a fullscreen app Space without Space-bounce, normal-level click-away/re-summon layering, and Mission Control window display/drag), real Space-return focus restoration (confirming macOS key-resignation / app-deactivation / `NSWorkspace.didActivateApplicationNotification` vs `activeSpaceDidChangeNotification` timing when swiping away from an active **Panel** vs clicking another app first, slow Mission Control transitions, visiting intermediate Spaces, and verifying background **Active turn** completion never steals focus or switches Spaces), secondary-window (**Settings** / **About**) Space isolation and multi-display **Panel** relocation across displays with "Displays have separate Spaces" (including summoning onto another display's fullscreen Space and clamping across different display sizes/Dock/menu-bar insets), and `SMAppService` Launch-at-Login registration in macOS System Settings require interactive desktop verification.
