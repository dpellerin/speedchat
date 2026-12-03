import Testing
import Foundation
@testable import ChatCore

@Test func centralLinkValidation() {
 #expect(LinkPolicy.url("https://example.com/path?q=one") != nil)
 #expect(LinkPolicy.url("HTTP://example.com") != nil)
 for raw in ["file:///etc/passwd","javascript:alert(1)","https://", "https://user:password@example.com", "https://example.com\nfoo","//example.com"] { #expect(LinkPolicy.url(raw) == nil) }
}

@Test func sessionGatesSendNewChatAndModelAndIgnoresLateOutput() throws {
 var session=ChatSession()
 #expect(session.phase == .unconfigured)
 let unconfiguredSend=session.beginSend("hi"); #expect(unconfiguredSend == nil)
 let ready=try JSONDecoder().decode(BridgeEvent.self,from:Data("{\"type\":\"ready\",\"messages\":[],\"model\":\"deepseek/deepseek-v4.1-flash\",\"models\":[{\"model\":\"deepseek/deepseek-v4.1-flash\",\"displayName\":\"DeepSeek V4.1 Flash\"}]}".utf8))
 session.receive(ready)
 #expect(session.selectedModel == "deepseek/deepseek-v4.1-flash")
 let first=session.beginSend(" hi \n"); #expect(first == "hi")
 let duplicate=session.beginSend("duplicate"); #expect(duplicate == nil)
 let busyNew=session.beginNewChat(), busyModel=session.beginModelChange("deepseek/deepseek-v4.1-flash"); #expect(!busyNew); #expect(!busyModel)
 session.receive(BridgeEvent(type:"delta",itemId:"a",delta:"Hello"))
 session.receive(BridgeEvent(type:"message",itemId:"a",text:"Hello!"))
 #expect(session.messages.last?.text == "Hello!")
 session.receive(BridgeEvent(type:"done")); #expect(session.canInteract)
 session.receive(BridgeEvent(type:"delta",itemId:"late",delta:"ignored"))
 #expect(session.messages.count == 2)
 let fresh=session.beginNewChat(), blocked=session.beginSend("blocked"); #expect(fresh); #expect(blocked == nil)
}

@Test func commandWClosesPanelWithoutStoppingResponse() {
 #expect(KeyboardPolicy.action(code:13,modifiers:[.command]) == .dismiss)
 #expect(KeyboardPolicy.action(code:13,modifiers:[.command],streaming:true) == .dismiss)
 #expect(KeyboardPolicy.action(code:13,modifiers:[]) == .normal)
 #expect(KeyboardPolicy.action(code:13,modifiers:[.control]) == .normal)
}

@Test func keyboardSendNewlineEscapeAndPages() {
 #expect(KeyboardPolicy.action(code:36,modifiers:[]) == .send)
 #expect(KeyboardPolicy.action(code:36,modifiers:[.shift]) == .newline)
 #expect(KeyboardPolicy.action(code:53,modifiers:[],streaming:true) == .stop)
 #expect(KeyboardPolicy.action(code:53,modifiers:[]) == .dismiss)
 #expect(KeyboardPolicy.action(code:45,modifiers:[.command]) == .newChat)
 #expect(KeyboardPolicy.action(code:45,modifiers:[.control]) == .newChat)
 #expect(KeyboardPolicy.action(code:116,modifiers:[]) == .pageUp)
 #expect(KeyboardPolicy.action(code:121,modifiers:[]) == .pageDown)
 #expect(KeyboardPolicy.action(code:8,modifiers:[.command]) == .normal)
}

@Test func keyboardLightboxDismissesOnEscapeAndBlocksOtherPanelShortcuts() {
 #expect(KeyboardPolicy.action(code:53,modifiers:[],streaming:false,showingHistory:false,showingLightbox:true) == .dismissLightbox)
 #expect(KeyboardPolicy.action(code:53,modifiers:[],streaming:true,showingHistory:false,showingLightbox:true) == .dismissLightbox)
 #expect(KeyboardPolicy.action(code:13,modifiers:[.command],streaming:false,showingHistory:false,showingLightbox:true) == .dismiss)
 #expect(KeyboardPolicy.action(code:40,modifiers:[.command],streaming:false,showingHistory:false,showingLightbox:true) == .normal)
 #expect(KeyboardPolicy.action(code:45,modifiers:[.command],streaming:false,showingHistory:false,showingLightbox:true) == .normal)
 #expect(KeyboardPolicy.action(code:36,modifiers:[],streaming:false,showingHistory:false,showingLightbox:true) == .normal)
}

@Test func fencedCodePartsIncludeUnfinishedStreamingBlock() {
 let parts=MarkdownBlocks.parse("Hello **world**\n```swift\nlet x = 1\n```\nAfter\n```math\nx²")
 #expect(parts.count == 4); #expect(parts[1].code); #expect(parts[1].language == "swift"); #expect(parts[1].text == "let x = 1")
 #expect(parts[3].code); #expect(parts[3].text == "x²")
}

@Test func proseBlocksGroupNonHeadingLinesForContiguousSelection() {
 let blocks=ProseBlocks.parse("# Overview\nFirst line\n- Bullet one\n> Quote\n## Next\nFinal line")
 #expect(blocks == [
  .init(text:"Overview",heading:true),
  .init(text:"First line\n•  Bullet one\n│  Quote",heading:false),
  .init(text:"Next",heading:true),
  .init(text:"Final line",heading:false),
 ])
}

@Test func errorsDoNotEnableUnconfiguredOrBusySession() throws {
 var session=ChatSession()
 session.unconfigured()
 session.receive(BridgeEvent(type:"error",message:"late error"))
 #expect(!session.canInteract)
 #expect(session.phase == .unconfigured)
 session.connecting(); session.receive(BridgeEvent(type:"error",message:"startup failed")); #expect(!session.canInteract)
 let data=Data("{\"type\":\"ready\",\"model\":\"deepseek/deepseek-v4.1-flash\"}".utf8)
 session.receive(try JSONDecoder().decode(BridgeEvent.self,from:data));_ = session.beginSend("Hello")
 session.receive(BridgeEvent(type:"error",message:"Blocked",busy:true)); #expect(session.streaming); #expect(!session.canInteract)
 #expect(!session.shouldStopIdle(hidden:true,elapsed:600))
 session.receive(BridgeEvent(type:"done")); #expect(session.canInteract); #expect(session.notice == "Blocked"); #expect(session.shouldStopIdle(hidden:true,elapsed:301)); #expect(!session.shouldStopIdle(hidden:false,elapsed:600))
}

@Test func openRouterCatalogHotReloadTransitionsBetweenUnconfiguredAndReady() throws {
 var session=ChatSession()
 session.receive(BridgeEvent(type:"unconfigured",messages:[],models:[],model:"",notice:ChatSession.unconfiguredNotice))
 #expect(session.phase == .unconfigured)
 #expect(!session.canSend)
 #expect(session.canOpenHistory)

 let update=try JSONDecoder().decode(BridgeEvent.self,from:Data("{\"type\":\"modelsUpdated\",\"model\":\"deepseek/deepseek-v4.1-flash\",\"models\":[{\"model\":\"deepseek/deepseek-v4.1-flash\",\"displayName\":\"DeepSeek V4.1 Flash\"},{\"model\":\"qwen/qwen3.8-flash\",\"displayName\":\"Qwen 3.8 Flash\"}]}".utf8))
 session.receive(update)
 #expect(session.phase == .ready)
 #expect(session.canSend)
 #expect(session.models.count == 2)
 #expect(session.selectedModel == "deepseek/deepseek-v4.1-flash")

 // Clearing the API key returns cleanly to .unconfigured when idle.
 session.receive(BridgeEvent(type:"modelsUpdated",models:[],model:"",notice:ChatSession.unconfiguredNotice))
 #expect(session.phase == .unconfigured)
 #expect(!session.canSend)
 #expect(session.canOpenHistory)
}

@Test func sessionHistoryGatingAndConversationIdTracking() {
 var session=ChatSession()
 // Unconfigured allows History; connecting blocks it.
 #expect(session.phase == .unconfigured)
 #expect(session.canOpenHistory)
 session.connecting()
 #expect(!session.canOpenHistory)

 // Ready allows History and tracks conversationId.
 session.receive(BridgeEvent(
  type:"ready",
  conversationId:"conv-1",
  messages:[ChatMessage(id:"u1",role:"user",text:"Hi")],
  models:[ChatModel(model:"deepseek/deepseek-v4.1-flash",displayName:"DeepSeek V4.1 Flash")],
  model:"deepseek/deepseek-v4.1-flash"
 ))
 #expect(session.canOpenHistory)
 #expect(session.conversationId == "conv-1")

 // Active turn blocks History; done restores History and updates conversationId.
 _ = session.beginSend("Follow up")
 #expect(!session.canOpenHistory)
 session.receive(BridgeEvent(type:"done",conversationId:"conv-1",executionID:session.executionID))
 #expect(session.canOpenHistory)

 // Model change and New Chat mutations block History until complete.
 let changingModel=session.beginModelChange("deepseek/deepseek-v4.1-flash")
 #expect(changingModel)
 #expect(!session.canOpenHistory)
 session.receive(BridgeEvent(type:"modelSelected",model:"deepseek/deepseek-v4.1-flash"))
 #expect(session.canOpenHistory)

 let startingNew=session.beginNewChat()
 #expect(startingNew)
 #expect(!session.canOpenHistory)
 session.receive(BridgeEvent(
  type:"ready",
  conversationId:nil,
  messages:[],
  models:[ChatModel(model:"deepseek/deepseek-v4.1-flash",displayName:"DeepSeek V4.1 Flash")],
  model:"deepseek/deepseek-v4.1-flash"
 ))
 #expect(session.canOpenHistory)
 #expect(session.conversationId == nil)

 // Unconfigured conversation keeps History allowed and preserves conversationId.
 session.receive(BridgeEvent(
  type:"unconfigured",
  conversationId:"conv-unconfigured",
  messages:[ChatMessage(id:"o1",role:"user",text:"Saved")],
  models:[],
  model:"deepseek/deepseek-v4.1-flash",
  notice:ChatSession.unconfiguredNotice
 ))
 #expect(session.phase == .unconfigured)
 #expect(session.canOpenHistory)
 #expect(!session.canSend)
 #expect(session.conversationId == "conv-unconfigured")
}

@Test func keyboardPolicySupportsHistoryModeWithoutOverridingSystemShortcuts() {
 // ⌘K toggles History in both normal and History modes, never with extra modifiers.
 #expect(KeyboardPolicy.action(code:40,modifiers:[.command]) == .toggleHistory)
 #expect(KeyboardPolicy.action(code:40,modifiers:[.command],showingHistory:true) == .toggleHistory)
 #expect(KeyboardPolicy.action(code:40,modifiers:[.command,.shift]) == .normal)
 #expect(KeyboardPolicy.action(code:40,modifiers:[]) == .normal)

 // History mode navigation, delete, & close shortcuts.
 #expect(KeyboardPolicy.action(code:53,modifiers:[],showingHistory:true) == .closeHistory)
 #expect(KeyboardPolicy.action(code:126,modifiers:[],showingHistory:true) == .historyUp)
 #expect(KeyboardPolicy.action(code:125,modifiers:[],showingHistory:true) == .historyDown)
 #expect(KeyboardPolicy.action(code:36,modifiers:[],showingHistory:true) == .historyOpen)
 #expect(KeyboardPolicy.action(code:76,modifiers:[],showingHistory:true) == .historyOpen)
 #expect(KeyboardPolicy.action(code:51,modifiers:[.command],showingHistory:true) == .historyDelete)
 #expect(KeyboardPolicy.action(code:51,modifiers:[],showingHistory:true) == .normal)
 #expect(KeyboardPolicy.action(code:51,modifiers:[.option],showingHistory:true) == .normal)
 #expect(KeyboardPolicy.action(code:51,modifiers:[.command,.shift],showingHistory:true) == .normal)
 #expect(KeyboardPolicy.action(code:51,modifiers:[.command],showingHistory:false) == .normal)
 #expect(KeyboardPolicy.action(code:45,modifiers:[.command],showingHistory:true) == .newChat)
 #expect(KeyboardPolicy.action(code:13,modifiers:[.command],showingHistory:true) == .dismiss)

 // Arrows and typing stay normal outside History mode.
 #expect(KeyboardPolicy.action(code:126,modifiers:[]) == .normal)
 #expect(KeyboardPolicy.action(code:125,modifiers:[]) == .normal)

 // Standard macOS Edit/system shortcuts remain untouched in both modes (C, V, X, Z, A, Q, comma).
 for code: UInt16 in [8, 9, 7, 6, 0, 12, 43] {
  #expect(KeyboardPolicy.action(code:code,modifiers:[.command],showingHistory:false) == .normal)
  #expect(KeyboardPolicy.action(code:code,modifiers:[.command],showingHistory:true) == .normal)
 }
}
