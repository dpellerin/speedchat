---
status: proposed
---

# Store image attachments as separate private files and scope submission to OpenRouter

SpeedChat persists [image attachments](../../GLOSSARY.md) outside conversation JSON files under `~/Library/Application Support/SpeedChat/attachments/<conversation-id>/<attachment-id>.<ext>` (`0700` directories, `0600` files), storing only lightweight metadata (identifier, media type, pixel dimensions, byte size) on each saved [message](../../GLOSSARY.md). Keeping binary image payloads out of `conversations/<id>.json` preserves fast [History](../../GLOSSARY.md) listing and search under [ADR 0004](0004-local-conversation-history.md) and keeps each conversation's image lifecycle tied to local deletion, retention pruning, and Clear All. Missing or unreadable attachment files degrade gracefully to placeholders rather than failing transcript rendering or follow-up sends.

Image submission is scoped to OpenRouter for now rather than Codex. Users may stage image attachments in a [draft](../../GLOSSARY.md) regardless of the selected model, while sending with staged images requires an OpenRouter model. Earlier image attachments replay on OpenRouter follow-ups within a bounded request budget (most recent 10 images / 20 MB combined payload, always preserving the current turn's images), and [Codex handoff](../../GLOSSARY.md) represents prior image messages in quoted history with text markers (for example, `[1 image attached]`). Storing normalized PNG/JPEG files locally keeps the storage model compatible with future Codex `localImage` support without schema rework.
