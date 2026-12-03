# SpeedChat repo guide

Use the [glossary](../../GLOSSARY.md) for conversation and model terms.

## Entry points

| Change | Start here |
| --- | --- |
| App launch, panel visibility, shortcuts, menus | [Entry.swift](../../Sources/SpeedChat/Entry.swift) starts AppKit. [AppDelegate.swift](../../Sources/SpeedChat/AppDelegate.swift) owns the panel and wires [WindowCoordinator.swift](../../Sources/SpeedChat/WindowCoordinator.swift), [HotKey.swift](../../Sources/SpeedChat/HotKey.swift), and `KeyboardPolicy`. |
| Composer, transcript, model picker, error details | [PanelView.swift](../../Sources/SpeedChat/PanelView.swift) and [Composer.swift](../../Sources/SpeedChat/Composer.swift). [ChatStore.swift](../../Sources/SpeedChat/ChatStore.swift) holds the draft and drives [ChatSession](../../Sources/ChatCore/Session.swift), the UI state machine. |
| Model availability and settings | [Settings.swift](../../Sources/SpeedChat/Settings.swift) saves preferences and triggers config reload. [OpenRouter.swift](../../Sources/ChatCore/OpenRouter.swift) loads OpenRouter configuration and default models. [ChatClient.swift](../../Sources/ChatCore/ChatClient.swift) builds the model catalog. |
| Conversation resume and saved history | `ChatClient.connect`, `newChat`, and `send` in [ChatClient.swift](../../Sources/ChatCore/ChatClient.swift). [StateStore.swift](../../Sources/ChatCore/StateStore.swift) and [ConversationHistory.swift](../../Sources/ChatCore/ConversationHistory.swift) handle local persistence, History browsing/deletion, and startup cleanup of legacy records. |

## Request flow

1. **Submit.** `ChatStore.send` calls `ChatSession.beginSend` to check readiness and reject a blank draft. The session adds the user message to the transcript and enters the sending phase. The store dispatches to the in-process [BridgeProcess](../../Sources/SpeedChat/BridgeProcess.swift), which calls `ChatClient.send`.
2. **Stream.** `ChatClient` snapshots the selected model for the turn and calls [OpenRouter.swift](../../Sources/ChatCore/OpenRouter.swift), which sends conversation history over HTTP, reads server-sent events, and requests a search-enabled pass when the model calls for web search.
3. **Render.** `ChatClient` uses [Render.swift](../../Sources/ChatCore/Render.swift) to resolve citations and normalize assistant text. The bridge batches text deltas and emits `BridgeEvent`s. `ChatStore` applies them to `ChatSession` on the main actor, where a final message replaces its streamed text and completion or error events update the status. For a blank or stale transcript after **New Chat**, trace the `ready` event through `ChatSession.transcriptID` to the scroll container in `PanelView`.
4. **Stop.** The Stop button and Escape during a response dispatch `interrupt`. `ChatClient` cancels the active OpenRouter stream and preserves the submitted message and any partial reply text. Command-W hides the panel while the turn continues.

Check the [privacy boundary](../../README.md#privacy--security-boundary) when changing credentials, persistence, or link handling. Keep Beam reasoning out of transcripts and preserve it only for Beam follow-ups.

## Verification

- **Behavior and integration.** Run `scripts/test.sh`. Start with [ChatCoreTests](../../Tests/ChatCoreTests) for state, history, streaming, and rendering. Use [NativeBridgeTests](../../Tests/NativeBridgeTests) for bridge, store, window, and settings behavior. OpenRouter tests use stubbed HTTP responses via `OpenRouterFetch`.
- **Native panel.** For UI changes, run `scripts/build-app.sh` followed by `scripts/smoke-ui.sh`. Check `docs/ui-smoke/report.json` for the relevant assertions and inspect the screenshots when layout changes. [UISmoke.swift](../../Sources/SpeedChat/UISmoke.swift) supplies the fixture events and assertions.
- **Desktop and live OpenRouter.** Use the scope notes in [Verification & Test Coverage](../verification.md) for the physical hotkey, Spaces and fullscreen transitions, Launch at Login, and checks that require live OpenRouter credentials.
