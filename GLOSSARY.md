# SpeedChat

SpeedChat is a native macOS quick-chat panel for conversations with OpenRouter models.

## Language

### Panel and conversation

**Panel**:
The keyboard-summoned window that shows either the active conversation (model picker, transcript, and composer) or History in place. An in-progress response can continue while the panel is hidden.

**Composer**:
The entry area where the user writes text, attaches images, and sends a message.

**Draft**:
The unsent text and image attachments in the composer, preserved per conversation while the app is running.

**Image attachment**:
An image included with a user message, either staged in a draft or saved with a conversation.
_Avoid_: file attachment, upload, media

**Conversation**:
The user's ongoing exchange with SpeedChat. It can continue across model switches and reopen from saved messages.
_Avoid_: thread, session, discussion

**Saved conversation**:
SpeedChat's local record of a conversation with at least one message. Its messages are the primary record when the conversation is reopened.

**History**:
The searchable list of saved conversations shown inside the panel for browsing, deleting, or reopening earlier conversations.
_Avoid_: archive, library, chat list

**Transcript**:
The messages shown in the panel for the current conversation, including the reply as it streams.

**Message**:
A user submission or an assistant reply in a conversation.

**Turn**:
One exchange initiated by sending a user message. A turn can complete, fail, or be stopped.

**Active turn**:
The turn whose response SpeedChat is preparing or receiving. It can be active before the provider starts work.

**Stop**:
The action that ends a turn’s response and keeps the submitted message in the conversation.

**New Chat**:
The action that starts a fresh conversation with an empty transcript and carries over the selected model.

### Models

**Model catalog**:
The available model choices in the picker, drawn from the configured OpenRouter model list.

**Selected model**:
The model checked in the picker, shown in the panel header, and requested for the next turn.

### Search and follow-ups

**Web search**:
An on-demand lookup through the provider for a turn that needs current information.

**Citation**:
A source link in an assistant reply that points to a web search result.

**Beam reasoning**:
Private response metadata used to continue a conversation with Beam. It stays out of the transcript and is reserved for Beam follow-ups.
