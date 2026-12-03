---
status: accepted
---

# Remove Codex/OpenAI support and run HTTP-only on OpenRouter

SpeedChat removes the local Codex CLI subprocess (`codex app-server`) and runs exclusively over HTTP against OpenRouter. Dropping Codex eliminates CLI discovery, isolated temp sandboxes, JSON-RPC reconnect/offline handling, Codex thread and rollout recovery, and cross-provider handoff quoting, leaving a self-contained macOS app with a single stateless HTTP pipeline that simplifies [image attachments](../../GLOSSARY.md) and future OpenAI-compatible providers.

On startup, SpeedChat deletes legacy [saved conversations](../../GLOSSARY.md) whose saved model is not an OpenRouter slug (no `/`) or that contain no saved messages, along with their local attachment directories, and strips legacy Codex metadata from remaining conversations on save. When no OpenRouter API key is configured, the [Panel](../../GLOSSARY.md) remains launchable with [History](../../GLOSSARY.md) accessible, disables Send, and shows an inline prompt to open Settings (`⌘,`), transitioning directly to Ready as soon as a key is saved.

This supersedes [ADR 0001](0001-saved-conversation-history.md) and retires the Codex-specific clauses in [ADR 0002](0002-keep-openrouter-submissions-on-stop.md)–[ADR 0005](0005-image-attachments.md) while preserving their OpenRouter, single-active-turn, local history, and image-attachment decisions.
