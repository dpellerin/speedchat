---
status: accepted
---

# Store image attachments as separate private files and bound multi-turn replay

SpeedChat persists [image attachments](../../GLOSSARY.md) outside conversation JSON files under `~/Library/Application Support/SpeedChat/attachments/<conversation-id>/<attachment-id>.<ext>` (`0700` directories, `0600` files), storing only lightweight metadata (identifier, media type, pixel dimensions, byte size) on each saved [message](../../GLOSSARY.md). Keeping binary image payloads out of `conversations/<id>.json` preserves fast [History](../../GLOSSARY.md) listing and search under [ADR 0004](0004-local-conversation-history.md) and keeps each conversation's image lifecycle tied to local deletion, retention pruning, and Clear All. Missing or unreadable attachment files degrade gracefully to placeholders rather than failing transcript rendering or follow-up sends.

To keep OpenRouter token spend and upload latency predictable in long [conversations](../../GLOSSARY.md), SpeedChat normalizes each attached image to a maximum longest edge of 1536 px (baking orientation, stripping EXIF/GPS metadata, and flattening animated GIFs) with a 5-image / 5 MB-per-image submission cap, and replays at most the 3 most recent earlier images within a 10 MB combined payload budget on follow-up [turns](../../GLOSSARY.md) (always preserving every image attached to the current turn). Older images trimmed by the budget are represented in API payloads as `[Earlier image omitted]` text markers rather than re-uploaded.
