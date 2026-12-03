import AppKit
import Foundation
import ChatCore

extension AppDelegate {
 func runUISmoke() async {
  var checks=[[String:Any]]()
  func check(_ name:String,_ condition:Bool) {checks.append(["name":name,"passed":condition])}
  let fixture="""
  {"type":"ready","model":"deepseek/deepseek-v4.1-flash","models":[{"model":"deepseek/deepseek-v4.1-flash","displayName":"DeepSeek V4.1 Flash"},{"model":"qwen/qwen3.8-flash","displayName":"Qwen 3.8 Flash"}],"messages":[{"id":"u","role":"user","text":"Show me a short example with a source and readable math."},{"id":"a","role":"assistant","text":"A **native** conversation, with *selectable prose*.\\n\\n- One useful point\\n- A second point\\n\\n[Example source](https://example.com)\\n\\n```swift\\nlet greeting = \\\"Hello, Mac\\\"\\nprint(greeting)\\n```\\n\\n```math\\nx² + y² = r²\\n```"}]}
  """
  do {
   func composerIn(_ view:NSView)->ComposerTextView? {
    if let text=view as? ComposerTextView {return text}
    return view.subviews.lazy.compactMap(composerIn).first
   }
   func findSearchBar(_ view:NSView)->HistorySearchBarNSView? {
    if let bar=view as? HistorySearchBarNSView {return bar}
    return view.subviews.lazy.compactMap(findSearchBar).first
   }
   func findSearchField(_ view:NSView)->HistorySearchTextField? {
    findSearchBar(view)?.field
   }
   func findDeleteButtons(_ view:NSView)->[HistoryDeleteNSButton] {
    var found=[HistoryDeleteNSButton]()
    if let button=view as? HistoryDeleteNSButton {found.append(button)}
    for sub in view.subviews {found += findDeleteButtons(sub)}
    return found
   }
   func findOpenSettingsButtons(_ view:NSView)->[OpenSettingsNSButton] {
    var found=[OpenSettingsNSButton]()
    if let button=view as? OpenSettingsNSButton {found.append(button)}
    for sub in view.subviews {found += findOpenSettingsButtons(sub)}
    return found
   }
   func findButtons(_ view:NSView)->[NSButton] {
    var found=[NSButton]()
    if let button=view as? NSButton {found.append(button)}
    for sub in view.subviews {found += findButtons(sub)}
    return found
   }
   func accessibleElements(_ element:Any,depth:Int=0)->[any NSAccessibilityProtocol] {
    guard depth < 30,let node=element as? any NSAccessibilityProtocol else {return []}
    return [node]+(node.accessibilityChildren() ?? []).flatMap{accessibleElements($0,depth:depth+1)}
   }
   func hasRenderedControl(named names:Set<String>,in window:NSWindow)->Bool {
    let lower=Set(names.map{$0.lowercased()})
    let axHit=accessibleElements(window).contains {el in
     let candidates=[el.accessibilityTitle(),el.accessibilityLabel(),el.accessibilityValue() as? String].compactMap{$0?.lowercased()}
     return candidates.contains(where:lower.contains)
    }
    let buttonHit=(window.contentView.map(findButtons) ?? []).contains {btn in
     let candidates=[btn.title,btn.accessibilityTitle(),btn.accessibilityLabel()].compactMap{$0?.lowercased()}
     return candidates.contains(where:lower.contains)
    }
    return axHit || buttonHit
   }
   let outputPath=CommandLine.arguments.firstIndex(of:"--smoke-output").flatMap {i in i+1<CommandLine.arguments.count ? CommandLine.arguments[i+1] : nil} ?? "/tmp/speedchat-ui-smoke"
   try? FileManager.default.createDirectory(atPath:outputPath,withIntermediateDirectories:true)
   let coldComposer=panel.contentView.flatMap(composerIn)
   check("Opening focuses editable composer before backend ready",coldComposer != nil && panel.firstResponder === coldComposer && coldComposer?.isEditable == true)
   panel.contentView?.layoutSubtreeIfNeeded();panel.displayIfNeeded()
   if let view=panel.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {view.cacheDisplay(in:view.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:outputPath+"/unconfigured-panel.png"))}
   let unconfiguredButtons=panel.contentView.map(findOpenSettingsButtons) ?? []
   let openSettingsBtn=unconfiguredButtons.first
   let unconfiguredSetupVisible=store.session.phase == .unconfigured && !store.session.canSend && store.session.canOpenHistory && openSettingsBtn != nil && openSettingsBtn?.visibleRect.isEmpty == false
   check("Unconfigured Panel omits Reconnect and Resend buttons",!hasRenderedControl(named:["Reconnect","Resend"],in:panel))
   openSettingsBtn?.performClick(nil)
   let openSettingsButtonWorked=settingsWindow?.isVisible == true && settingsWindow?.isKeyWindow == true
   settingsWindow?.orderOut(nil)
   show()
   let ready=try JSONDecoder().decode(BridgeEvent.self,from:Data(fixture.utf8))
   store.session.receive(BridgeEvent(type:"modelsUpdated",models:ready.models,model:ready.model))
   try await Task.sleep(for:.milliseconds(200))
   panel.contentView?.layoutSubtreeIfNeeded();panel.displayIfNeeded()
   let transitionedToReady=store.session.phase == .ready && store.session.canSend && (panel.contentView.map(findOpenSettingsButtons) ?? []).isEmpty
   check("Unconfigured empty Panel shows inline setup prompt with working Open Settings button and transitions directly to Ready",unconfiguredSetupVisible && openSettingsButtonWorked && transitionedToReady)
   let headerModel=PanelView.headerModelLabel(for:store.session)
   check("Header shows flat OpenRouter model picker and selected model with no rerouted suffix",
         store.session.models.count == 2 &&
         store.session.models.allSatisfy {$0.model.contains("/")} &&
         headerModel == "DeepSeek V4.1 Flash" &&
         !headerModel.contains("routed"))
   store.session.receive(ready)
   // SwiftUI mounts the new transcript on a later main-actor turn. Inspecting
   // synchronously can see the previous empty tree on a cold CI launch.
   try await Task.sleep(for:.milliseconds(400))
   panel.contentView?.layoutSubtreeIfNeeded();panel.displayIfNeeded()
   func findDrag(_ view:NSView)->HeaderDragView? {if let drag=view as? HeaderDragView {return drag};return view.subviews.lazy.compactMap(findDrag).first}
   check("Header stays compact",panel.contentView.flatMap(findDrag).map{$0.bounds.height <= 32} ?? false)
   func findProse(_ view:NSView)->[LinkCursorView] {
    var found=[LinkCursorView]()
    if let prose=view as? LinkCursorView {found.append(prose)}
    for sub in view.subviews {found += findProse(sub)}
    return found
   }
   func renderedLinkHoverMatches() -> Bool {
    guard let content=panel.contentView,
          let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) else {return false}
    content.cacheDisplay(in:content.bounds,to:bitmap)
    let probes=findProse(content)
    var hits=0,misses=0
    // Use actual blue link pixels as an independent oracle, rather than testing
    // TextKit rectangles against themselves. Convert through the hosting view
    // so this also exercises flipped coordinates and transcript positioning.
    for y in 0..<bitmap.pixelsHigh {
     for x in 0..<bitmap.pixelsWide {
      guard let color=bitmap.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB),
            color.blueComponent > color.redComponent+0.2,
            color.blueComponent > color.greenComponent+0.1 else {continue}
      let pixelY=(CGFloat(y)+0.5)*content.bounds.height/CGFloat(bitmap.pixelsHigh)
      let point=NSPoint(x:(CGFloat(x)+0.5)*content.bounds.width/CGFloat(bitmap.pixelsWide),y:content.isFlipped ? pixelY : content.bounds.height-pixelY)
      for prose in probes {
       let local=prose.convert(point,from:content)
       guard prose.bounds.contains(local) else {continue}
       if prose.linkURL(at:local)?.absoluteString == "https://example.com" {hits += 1} else {misses += 1}
      }
     }
    }
    return hits > 0 && misses == 0
   }
   let proseViews=panel.contentView.map(findProse) ?? []
   let linkCursorConfigured=proseViews.contains {prose in
    let storage=prose.storage
    let text=storage.string as NSString
    let range=text.range(of:"Example source")
    guard range.location != NSNotFound else {return false}
    let cursor=storage.attribute(.cursor,at:range.location,effectiveRange:nil) as? NSCursor
    let link=storage.attribute(.link,at:range.location,effectiveRange:nil) as? URL
    return cursor == NSCursor.pointingHand && link?.absoluteString == "https://example.com"
   }
   check("Links configure pointing-hand cursor and validated URL",linkCursorConfigured)
   check("App stays in Accessory activation policy",NSApp.activationPolicy() == .accessory)
   check("Panel is visible, normal-level and resizable",panel.isVisible && panel.level == .normal && !panel.isFloatingPanel && panel.styleMask.contains(.resizable))
   check("Panel stays visible when app deactivates",!panel.hidesOnDeactivate)
   check("Panel uses single-Space, Mission Control, and fullscreen auxiliary behavior",panel.collectionBehavior.contains(.moveToActiveSpace) && panel.collectionBehavior.contains(.managed) && panel.collectionBehavior.contains(.fullScreenAuxiliary) && !panel.collectionBehavior.contains(.canJoinAllSpaces))
   func findComposer(_ view:NSView)->ComposerTextView? {if let text=view as? ComposerTextView {return text};for child in view.subviews {if let found=findComposer(child) {return found}};return nil}
   if let view=panel.contentView.flatMap(findComposer) {
    check("Native composer can receive focus",panel.makeFirstResponder(view))
    store.draft="Line one";view.string="Line one";view.setSelectedRange(NSRange(location:8,length:0))
    func event(_ key:UInt16,_ flags:NSEvent.ModifierFlags,_ chars:String)->NSEvent {NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,windowNumber:panel.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:key)!}
    view.keyDown(with:event(36,.shift,"\r"));check("Shift Enter inserts native newline",view.string.contains("\n"))
    view.keyDown(with:event(36,[],"\r"));check("Enter sends exactly one request",store.fixtureCommands.filter{if case .send = $0 {return true};return false}.count == 1)
    store.newChat();check("New chat blocked during streaming",!store.fixtureCommands.contains(.newChat))
    store.interrupt();check("Stop sends interrupt",{if case .interrupt = store.fixtureCommands.last {return true};return false}())
    store.session.receive(BridgeEvent(type:"done"));store.newChat();check("New chat available after completion",store.fixtureCommands.last == .newChat)
   } else {check("Native composer is mounted",false)}
   let savedClipboard=NSPasteboard.general.string(forType:.string)
   NativeActions.copy("SpeedChat smoke clipboard");check("Native clipboard copy",NSPasteboard.general.string(forType:.string) == "SpeedChat smoke clipboard")
   if let savedClipboard {NativeActions.copy(savedClipboard)}
   check("Unsafe URL is never opened",!NativeActions.open(URL(fileURLWithPath:"/tmp/blocked")))
   showSettings()
   check("Panel stays visible when another window receives focus",panel.isVisible && settingsWindow?.isKeyWindow == true)
   check("Settings window uses single-Space move-to-active-Space behavior",settingsWindow?.collectionBehavior.contains(.moveToActiveSpace) == true && settingsWindow?.collectionBehavior.contains(.canJoinAllSpaces) == false)
   func hasScrollView(_ view:NSView)->Bool {if view is NSScrollView {return true};return view.subviews.contains(where:hasScrollView)}
   if let settingsContent=settingsWindow?.contentView {
    settingsContent.layoutSubtreeIfNeeded()
    check("Settings window has no scroll bar and fits content",!hasScrollView(settingsContent) && abs(settingsContent.bounds.height - settingsContent.fittingSize.height) <= 2)
    let hasPasteMenu=NSApp.mainMenu?.items.compactMap{$0.submenu}.flatMap{$0.items}.contains{$0.keyEquivalent == "v" && $0.action == #selector(NSText.paste(_:))} ?? false
    check("Edit menu enables Command-V paste in Settings fields",hasPasteMenu)
   } else {check("Settings window has no scroll bar and fits content",false)}
   toggleFromHotKey()
   let raisedComposer=panel.contentView.flatMap(composerIn)
   check("Smart-toggle raises and focuses unfocused panel on current Space",panel.isVisible && panel.isKeyWindow && raisedComposer != nil && panel.firstResponder === raisedComposer)
   settingsWindow?.orderOut(nil)
   showAbout()
   check("About window uses single-Space move-to-active-Space behavior",aboutWindow?.collectionBehavior.contains(.moveToActiveSpace) == true && aboutWindow?.collectionBehavior.contains(.canJoinAllSpaces) == false)
   let about=AboutInfo.current()
   let bundleVersion=(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String) ?? ""
   let bundleBuild=(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String) ?? ""
   let stamped=(Bundle.main.object(forInfoDictionaryKey:"SpeedChatBuildDate") as? String) ?? ""
   let built=AboutInfo.parseBuildDate(stamped)
   let zone=built.flatMap{TimeZone.current.abbreviation(for:$0)} ?? ""
   let copyright=(Bundle.main.object(forInfoDictionaryKey:"NSHumanReadableCopyright") as? String)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
   check("About window shows the bundled version, local build time, and copyright",aboutWindow?.isVisible == true && aboutWindow?.isKeyWindow == true && aboutWindow?.title == "About SpeedChat" && !bundleVersion.isEmpty && about.versionLine.contains(bundleVersion) && about.versionLine.contains("(\(bundleBuild))") && built != nil && about.buildDateLine.hasPrefix("Built ") && !zone.isEmpty && about.buildDateLine.contains(zone) && !copyright.isEmpty && about.copyright == copyright)
   aboutWindow?.orderOut(nil)
   show()
   try await Task.sleep(for:.milliseconds(100))
   showFromMenu()
   let keptOpenFromMenu=panel.isVisible && panel.isKeyWindow
   toggleFromHotKey()
   let hiddenBySmartToggle = !panel.isVisible
   toggleFromHotKey()
   let reopenedComposer=panel.contentView.flatMap(composerIn)
   let reopenedBySmartToggle=panel.isVisible && panel.isKeyWindow && reopenedComposer != nil && panel.firstResponder === reopenedComposer
   check("Menu bar Show keeps focused panel open and smart-toggle hides then reopens with composer focus",keptOpenFromMenu && hiddenBySmartToggle && reopenedBySmartToggle)
   let warm=store.warmReopens;store.bridge=BridgeProcess();hide();show();check("Reopen reuses bridge",store.warmReopens == warm+1);store.stop()
   store.session.receive(ready);store.focusToken += 1
   Task { @MainActor in
    try? await Task.sleep(for:.milliseconds(400))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    checks.append(["name":"Layout changes preserve transcript following","passed":self.store.followBottom])
    check("Link hover matches visible link glyphs after multiple paragraphs",renderedLinkHoverMatches())
    let path=outputPath
    if let view=self.panel.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {view.cacheDisplay(in:view.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/panel.png"))}
    if let settingsView=self.settingsWindow?.contentView,let bitmap=settingsView.bitmapImageRepForCachingDisplay(in:settingsView.bounds) {settingsView.cacheDisplay(in:settingsView.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/settings.png"))}
    // Start at the narrow panel width used by the reported blank transcript.
    self.panel.setContentSize(NSSize(width:580,height:740))
    for reset in 0..<5 {
     let longHistory=(0..<8).map { index in
      ChatMessage(id:"old-\(reset)-\(index)",role:index.isMultiple(of:2) ? "user" : "assistant",text:String(repeating:"Earlier conversation text. ",count:15))
     }
     self.store.session.receive(BridgeEvent(type:"ready",messages:longHistory,models:ready.models,model:"qwen/qwen3.8-flash"))
     try? await Task.sleep(for:.milliseconds(150))
     self.scroll.page(100)
     try? await Task.sleep(for:.milliseconds(100))
     self.store.newChat()
     self.store.session.receive(BridgeEvent(type:"ready",messages:[],models:ready.models,model:"qwen/qwen3.8-flash"))
     try? await Task.sleep(for:.milliseconds(100))
     if reset.isMultiple(of:2) {self.hide()}
     self.store.draft="Hello in the new chat"
     self.store.send()
     self.store.session.receive(BridgeEvent(type:"message",itemId:"new-reply-\(reset)",text:"New chat response is visible."))
     self.store.session.receive(BridgeEvent(type:"done"))
     try? await Task.sleep(for:.milliseconds(150))
     self.show()
     try? await Task.sleep(for:.milliseconds(150))
     self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
     let newReplyViews=self.panel.contentView.map(findProse) ?? []
     check("New chat \(reset) renders reply after clearing a scrolled transcript",newReplyViews.contains {
      $0.storage.string == "New chat response is visible." && !$0.visibleRect.isEmpty
     })
     if let view=self.panel.contentView,let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {view.cacheDisplay(in:view.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/new-chat-\(reset).png"))}
    }
    let pending=ChatMessage(id:"delivery-prompt",role:"user",text:"When does the orchard open?")
    let reply=ChatMessage(id:"live-reply",role:"assistant",text:"The orchard opens at noon.")
    let unconfiguredNotice=ChatSession.unconfiguredNotice
    self.store.session.receive(BridgeEvent(type:"unconfigured",conversationId:"conv-unconfigured-a",messages:[pending,reply],models:[],model:"deepseek/deepseek-v4.1-flash",notice:unconfiguredNotice))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    check("Panel shows the saved conversation while unconfigured",
          self.store.session.phase == .unconfigured && !self.store.session.canSend && self.store.fixtureStatusNotice == unconfiguredNotice &&
          !hasRenderedControl(named:["Reconnect","Resend"],in:self.panel) &&
          (self.panel.contentView.map(findProse) ?? []).contains {$0.storage.string == reply.text && !$0.visibleRect.isEmpty})

    // Conversation History smoke checks: status menu entry, unconfigured browse/open,
    // online in-place UI with compact header, keyboard navigation, scroll-to-bottom,
    // per-conversation draft preservation, and Esc / hide abandon back to composer focus.
    check("Status menu includes History with Command-K shortcut",
          Self.statusMenuSpec.contains {$0.title == "History" && $0.key == "k" && $0.action == #selector(AppDelegate.showHistory)})

    let smokeNow=Date()
    let iso=ISO8601DateFormatter()
    iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
    let historyA=HistoryEntry(id:"conv-unconfigured-a",title:"Orchard opening hours",updatedAt:iso.string(from:smokeNow.addingTimeInterval(-120)),preview:"The orchard opens at noon.",model:"deepseek/deepseek-v4.1-flash",messageCount:2)
    let historyB=HistoryEntry(id:"conv-older-b",title:"Lisbon weekend itinerary",updatedAt:iso.string(from:smokeNow.addingTimeInterval(-7200)),preview:"Start in Alfama and ride Tram 28.",model:"qwen/qwen3.8-flash",messageCount:10)

    self.store.openHistory()
    self.store.receive(BridgeEvent(type:"history",history:[]))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let emptyHistoryRendered=self.panel.contentView.map{!hasScrollView($0) && composerIn($0) == nil} ?? false
    let searchFieldOnOpen=self.panel.contentView.flatMap(findSearchField)
    check("History search bar receives keyboard focus automatically when History opens",
          searchFieldOnOpen != nil && searchFieldOnOpen?.isFocusedInWindow == true)
    self.store.receive(BridgeEvent(type:"history",history:[historyA,historyB]))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let historyWindows=NSApp.windows.filter{$0 !== self.panel && $0.isVisible}
    let historyHeaderCompact=self.panel.contentView.flatMap(findDrag).map{$0.bounds.height <= 32} ?? false
    let populatedHistoryScrollable=self.panel.contentView.map{hasScrollView($0) && composerIn($0) == nil} ?? false
    check("History opens in-place inside Panel while unconfigured with empty state and compact header",
          self.store.showingHistory && historyWindows.isEmpty && historyHeaderCompact && emptyHistoryRendered && populatedHistoryScrollable &&
          self.store.fixtureCommands.last == .listHistory())
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/history.png"))}

    self.store.moveHistorySelection(1)
    self.store.openSelectedHistoryConversation()
    let unconfiguredResumedMessages=(0..<14).map {idx in
     if idx == 1 {
      return ChatMessage(id:"lisbon-1",role:"assistant",text:"Ride Tram 28 through historic Alfama at sunrise.")
     }
     return ChatMessage(id:"lisbon-\(idx)",role:idx.isMultiple(of:2) ? "user" : "assistant",text:idx == 13 ? "Final Lisbon recommendation at bottom." : String(repeating:"Lisbon notes paragraph \(idx). ",count:14))
    }
    self.store.receive(BridgeEvent(type:"unconfigured",conversationId:historyB.id,messages:unconfiguredResumedMessages,models:[],model:"qwen/qwen3.8-flash",notice:unconfiguredNotice))
    try? await Task.sleep(for:.milliseconds(200))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    check("Selecting a saved conversation while unconfigured opens it in read-only mode scrolled to bottom",
          !self.store.showingHistory && self.store.session.phase == .unconfigured && self.store.session.conversationId == historyB.id &&
          self.store.fixtureCommands.last == .openConversation(conversationId:historyB.id) &&
          (self.panel.contentView.map(findProse) ?? []).contains {$0.storage.string == "Final Lisbon recommendation at bottom." && !$0.visibleRect.isEmpty})

    // Online ready mode: search bar no-match empty state, inline clear, Esc with query text,
    // and selecting a search match (including re-selecting the active conversation) scrolling to the matched message with Latest pill available.
    self.store.receive(BridgeEvent(type:"ready",conversationId:historyB.id,messages:unconfiguredResumedMessages,models:ready.models,model:"qwen/qwen3.8-flash"))
    self.store.draft="Unsent Lisbon note"
    self.store.openHistory()
    try? await Task.sleep(for:.milliseconds(150))
    let searchBarWhenEmpty=self.panel.contentView.flatMap(findSearchBar)
    let clearHiddenWhenEmpty=searchBarWhenEmpty?.clearButton.isHidden == true
    self.store.updateHistoryQuery("nonexistent xylophone")
    self.store.receive(BridgeEvent(type:"history",history:[],query:"nonexistent xylophone"))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let noMatchStateRendered=self.store.fixtureHistoryEmptyTitle == "No matching conversations"
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/history-no-matches.png"))}
    let noMatchNoScrollView=self.panel.contentView.map{!hasScrollView($0)} ?? false
    let searchBarWithQuery=self.panel.contentView.flatMap(findSearchBar)
    let clearVisibleWhenNonEmpty=searchBarWithQuery?.clearButton.isHidden == false
    searchBarWithQuery?.clearButton.performClick(nil)
    try? await Task.sleep(for:.milliseconds(100))
    let searchFieldAfterClear=self.panel.contentView.flatMap(findSearchField)
    check("History search shows No matching conversations empty state",
          noMatchStateRendered && noMatchNoScrollView)
    check("History search inline clear button appears when non-empty and clears while keeping focus",
          clearHiddenWhenEmpty && clearVisibleWhenNonEmpty &&
          self.store.historyQuery.isEmpty && searchBarWithQuery?.clearButton.isHidden == true &&
          searchFieldAfterClear?.isFocusedInWindow == true)

    // Press Esc while query text is in the search bar: closes History in one keypress, keeping draft & composer focus.
    self.store.updateHistoryQuery("alfama")
    let matchedLisbon=HistoryEntry(
     id:historyB.id,
     title:historyB.title,
     updatedAt:historyB.updatedAt,
     preview:"Ride Tram 28 through historic Alfama at sunrise.",
     model:historyB.model,
     messageCount:unconfiguredResumedMessages.count,
     previewMatchRanges:[HistoryMatchRange(start:30,end:36)],
     firstMatchingMessageId:"lisbon-1"
    )
    self.store.receive(BridgeEvent(type:"history",history:[matchedLisbon],query:"alfama"))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/history-search.png"))}
    if let escEvent=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:self.panel.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53) {
     if let field=self.panel.contentView.flatMap(findSearchField),let editor=field.currentEditor() {
      editor.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
     } else {
      self.panel.sendEvent(escEvent)
     }
    }
    try? await Task.sleep(for:.milliseconds(150))
    let composerAfterEsc=self.panel.contentView.flatMap(composerIn)
    check("Pressing Esc with text in History search closes History in one keypress with draft intact and composer focused",
          !self.store.showingHistory && self.store.historyQuery.isEmpty && self.store.session.conversationId == historyB.id &&
          self.store.draft == "Unsent Lisbon note" && composerAfterEsc != nil && self.panel.firstResponder === composerAfterEsc)

    // Re-selecting the currently active conversation from a non-empty search query closes History,
    // scrolls directly to the first matching message near the top, and leaves the Latest pill available!
    self.store.openHistory()
    self.store.updateHistoryQuery("alfama")
    self.store.receive(BridgeEvent(type:"history",history:[matchedLisbon],query:"alfama"))
    try? await Task.sleep(for:.milliseconds(100))
    self.store.openSelectedHistoryConversation()
    let searchOpenCommand=self.store.fixtureCommands.last
    self.store.receive(BridgeEvent(
     type:"ready",
     conversationId:historyB.id,
     messages:unconfiguredResumedMessages,
     models:ready.models,
     model:"qwen/qwen3.8-flash",
     scrollToMessageId:"lisbon-1"
    ))
    try? await Task.sleep(for:.milliseconds(250))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/history-scroll-match.png"))}
    let matchedMessageVisible=(self.panel.contentView.map(findProse) ?? []).contains {
     $0.storage.string == "Ride Tram 28 through historic Alfama at sunrise." && !$0.visibleRect.isEmpty
    }
    check("Selecting a search match (including active conversation) scrolls to matching message with Latest pill available",
          !self.store.showingHistory &&
          searchOpenCommand == .openConversation(conversationId:historyB.id,scrollToMessageId:"lisbon-1") &&
          matchedMessageVisible && !self.store.followBottom && self.store.draft == "Unsent Lisbon note")

    self.store.openHistory()
    self.hide()
    let hiddenResetHistory = !self.store.showingHistory
    self.show()
    try? await Task.sleep(for:.milliseconds(150))
    let composerAfterHide=self.panel.contentView.flatMap(composerIn)
    check("Hiding Panel while History is open abandons History and focuses composer on reopen",
          hiddenResetHistory && !self.store.showingHistory && self.store.draft == "Unsent Lisbon note" &&
          composerAfterHide != nil && self.panel.firstResponder === composerAfterHide)

    self.store.send()
    self.store.openHistory()
    let blockedWhileStreaming = !self.store.showingHistory && self.store.session.streaming
    self.store.receive(BridgeEvent(type:"done",conversationId:historyB.id,executionID:self.store.session.executionID))
    check("History is blocked while an active turn is streaming",blockedWhileStreaming && self.store.session.canOpenHistory)

    // Individual deletion (#25): row delete button exposed on selected row, row click & ⌘⌫ confirmation/cancel,
    // deleting active conversation + deleting all saved conversations -> "No saved conversations yet" empty state,
    // and abandoning History lands cleanly on a fresh blank New Chat with clean Draft and composer focus.
    self.store.draft="Draft to discard on active delete"
    self.store.openHistory()
    self.store.receive(BridgeEvent(type:"history",history:[historyA,historyB],query:""))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let initialDeleteButtons=self.panel.contentView.map(findDeleteButtons) ?? []
    let deleteButtonExposedForSelectedRow=initialDeleteButtons.count == 1 &&
     initialDeleteButtons.first?.accessibilityIdentifier() == "history-delete-\(historyA.id)"
    self.store.moveHistorySelection(1) // select active historyB
    try? await Task.sleep(for:.milliseconds(100))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let movedDeleteButtons=self.panel.contentView.map(findDeleteButtons) ?? []
    let deleteButtonMovedToSelectedRow=movedDeleteButtons.count == 1 &&
     movedDeleteButtons.first?.accessibilityIdentifier() == "history-delete-\(historyB.id)"
    let cmdsBeforeDeletePrompt=self.store.fixtureCommands.count
    movedDeleteButtons.first?.performClick(nil)
    let promptedViaButton=self.store.pendingDeleteEntry == historyB && self.store.fixtureCommands.count == cmdsBeforeDeletePrompt
    self.store.cancelDeleteHistoryConversation()
    let cancelledDeleteKeepsState=self.store.pendingDeleteEntry == nil &&
     self.store.historyEntries == [historyA,historyB] &&
     self.store.session.conversationId == historyB.id &&
     self.store.draft == "Draft to discard on active delete" &&
     self.store.fixtureCommands.count == cmdsBeforeDeletePrompt
    check("History exposes delete button on selected row, opens confirmation on click, and cancels cleanly",
          deleteButtonExposedForSelectedRow && deleteButtonMovedToSelectedRow && promptedViaButton && cancelledDeleteKeepsState)

    // Trigger via ⌘⌫ path, confirm deletion of active historyB, then delete remaining historyA -> empty state,
    // then abandon History -> fresh blank New Chat with clean Draft and focused composer.
    let promptedViaShortcut=self.store.requestDeleteSelectedHistoryConversation() && self.store.pendingDeleteEntry == historyB
    self.store.confirmDeleteHistoryConversation()
    let deletedActiveCmd=self.store.fixtureCommands.last
    self.store.receive(BridgeEvent(
     type:"ready",
     conversationId:nil,
     messages:[],
     models:ready.models,
     model:"qwen/qwen3.8-flash",
     notice:"New chat",
     clearedActiveConversation:true
    ))
    self.store.receive(BridgeEvent(type:"history",history:[historyA],clearedActiveConversation:true,query:""))
    try? await Task.sleep(for:.milliseconds(100))
    self.store.requestDeleteHistoryConversation(historyA)
    self.store.confirmDeleteHistoryConversation()
    let deletedLastCmd=self.store.fixtureCommands.last
    self.store.receive(BridgeEvent(type:"history",history:[],clearedActiveConversation:false,query:""))
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let emptyAfterDeleteRendered=self.store.fixtureHistoryEmptyTitle == "No saved conversations yet"
    let emptyAfterDeleteNoScroll=self.panel.contentView.map{!hasScrollView($0)} ?? false
    self.store.closeHistory()
    try? await Task.sleep(for:.milliseconds(150))
    let composerAfterDeleteAbandon=self.panel.contentView.flatMap(composerIn)
    check("Confirming deletion removes active conversation, shows empty state when all deleted, and abandons to blank New Chat",
          promptedViaShortcut &&
          deletedActiveCmd == .deleteConversation(conversationId:historyB.id) &&
          deletedLastCmd == .deleteConversation(conversationId:historyA.id) &&
          emptyAfterDeleteRendered && emptyAfterDeleteNoScroll &&
          !self.store.showingHistory && self.store.session.conversationId == nil &&
          self.store.session.messages.isEmpty && self.store.draft.isEmpty &&
          composerAfterDeleteAbandon != nil && self.panel.firstResponder === composerAfterDeleteAbandon)

    // Settings History retention & Clear All History wiring in fixture mode (restoring UserDefaults afterward).
    let savedRetentionRaw=self.preferences.defaults.object(forKey:"historyRetention")
    let savedRetentionPolicy=self.preferences.historyRetention
    let fifteenDaysAgo=HistoryEntry(id:"conv-15d",title:"Fifteen days ago",updatedAt:iso.string(from:smokeNow.addingTimeInterval(-15*86_400)),preview:"Older reply.",model:"deepseek/deepseek-v4.1-flash",messageCount:2)
    self.store.receive(BridgeEvent(type:"history",history:[historyA,fifteenDaysAgo]))
    self.preferences.historyRetention = .days30
    self.preferences.refreshHistoryCount()
    let countRefreshed=self.preferences.savedHistoryCount == 2
    self.preferences.requestHistoryRetention(.days7)
    let promptedShrink=self.preferences.pendingHistoryConfirmation == .shortenRetention(target:.days7,previous:.days30,affectedCount:1)
    let shrinkMessageClean=self.preferences.pendingHistoryConfirmation?.message.localizedCaseInsensitiveContains("Codex") == false
    self.preferences.cancelHistoryConfirmation()
    let cancelledReverted=self.preferences.pendingHistoryConfirmation == nil && self.preferences.historyRetention == .days30
    self.preferences.requestHistoryRetention(.days7)
    self.preferences.confirmHistoryConfirmation()
    let confirmedPrune=self.store.fixtureCommands.last == .applyRetention(.days7)
    self.preferences.requestClearAllHistory()
    let promptedClearAll=self.preferences.pendingHistoryConfirmation == .clearAll(affectedCount:2)
    let clearAllMessageClean=self.preferences.pendingHistoryConfirmation?.message.localizedCaseInsensitiveContains("Codex") == false
    let singleDeleteMessageClean = !PanelView.deleteConversationMessage(for:historyB.title).localizedCaseInsensitiveContains("Codex")
    let settingsStatusClean = !self.preferences.openRouterStatus.localizedCaseInsensitiveContains("OpenAI")
    self.preferences.confirmHistoryConfirmation()
    let confirmedClearAll=self.store.fixtureCommands.last == .clearHistory
    self.preferences.historyRetention=savedRetentionPolicy
    if let savedRetentionRaw {self.preferences.defaults.set(savedRetentionRaw,forKey:"historyRetention")}
    else {self.preferences.defaults.removeObject(forKey:"historyRetention")}
    check("Settings History retention confirms shrink, reverts on cancel, and dispatches prune and Clear All",
          countRefreshed && promptedShrink && cancelledReverted && confirmedPrune && promptedClearAll && confirmedClearAll)
    check("History confirmation dialogs and Settings status omit Codex and OpenAI copy",
          shrinkMessageClean && clearAllMessageClean && singleDeleteMessageClean && settingsStatusClean)

    if CommandLine.arguments.contains("--new-chat-smoke") {
     let failures=checks.filter{($0["passed"] as? Bool) != true}.count
     let report:[String:Any]=["checks":checks,"passed":checks.count-failures,"failed":failures]
     if let data=try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]) {try? data.write(to:URL(fileURLWithPath:path+"/report.json"))}
     exit(failures == 0 ? 0 : 1)
    }

    // Image attachments smoke checks (#37)
    @MainActor func findAttachButtons(_ view:NSView)->[AttachImagesNSButton] {
     var found=[AttachImagesNSButton]()
     if let button=view as? AttachImagesNSButton {found.append(button)}
     for sub in view.subviews {found += findAttachButtons(sub)}
     return found
    }
    let imgSmokeDir=FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-ui-smoke-img-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at:imgSmokeDir,withIntermediateDirectories:true)
    defer {try? FileManager.default.removeItem(at:imgSmokeDir)}
    let smokePNGURL=imgSmokeDir.appendingPathComponent("smoke.png")
    let smokeBadURL=imgSmokeDir.appendingPathComponent("skip.txt")
    if let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:64,pixelsHigh:48,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) {
     NSGraphicsContext.saveGraphicsState()
     NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
     NSColor.systemBlue.setFill();NSBezierPath(rect:NSRect(x:0,y:0,width:64,height:48)).fill()
     NSGraphicsContext.restoreGraphicsState()
     try? rep.representation(using:.png,properties:[:])?.write(to:smokePNGURL)
    }
    try? Data("unsupported".utf8).write(to:smokeBadURL)
    let savedSmokeStateURL=self.store.stateURL
    let smokeStateURL=imgSmokeDir.appendingPathComponent("state.json")
    self.store.stateURL=smokeStateURL
    let missingAttachment=ImageAttachment(id:"missing-img",mediaType:"image/png",width:64,height:48,byteSize:128)
    let validSavedAttachment:ImageAttachment
    if let normalized=try? ImageAttachmentNormalizer.normalize(fileURL:smokePNGURL,id:"saved-img"),
       let savedMeta=try? StateStore.saveAttachment(normalized,conversationId:"smoke-conv",stateURL:smokeStateURL) {
     validSavedAttachment=savedMeta
    } else {
     validSavedAttachment=ImageAttachment(id:"saved-img",mediaType:"image/png",width:64,height:48,byteSize:128)
    }
    self.store.session.receive(BridgeEvent(
     type:"ready",
     conversationId:"smoke-conv",
     messages:[
      ChatMessage(id:"u-img-1",role:"user",text:"Here is a screenshot.",attachments:[validSavedAttachment]),
      ChatMessage(id:"u-img-missing",role:"user",text:"",attachments:[missingAttachment])
     ],
     models:ready.models,
     model:ready.model
    ))
    self.store.draft=""
    self.store.draftAttachments=[]
    self.show()
    try? await Task.sleep(for:.milliseconds(200))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let attachButtons=self.panel.contentView.map(findAttachButtons) ?? []
    let attachBtn=attachButtons.first
    let attachButtonReady=attachBtn != nil && attachBtn?.isEnabled == true
    self.store.pickImageFiles={[smokePNGURL,smokeBadURL]}
    attachBtn?.performClick(nil)
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let stagedAndNoticed=self.store.draftAttachments.count == 1 && (self.store.attachmentNotice?.contains("unsupported") == true) && self.store.canSendDraft
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {
     content.cacheDisplay(in:content.bounds,to:bitmap)
     try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/attachments-panel.png"))
    }
    let hasUnavailableLabel=self.store.fixtureUnavailableAttachmentIds.contains(missingAttachment.id) || (self.panel.map {accessibleElements($0)} ?? []).contains {el in
     [el.accessibilityLabel(),el.accessibilityTitle(),el.accessibilityValue() as? String].compactMap{$0}.contains("Image unavailable")
    }
    // In-panel image lightbox & Copy checks (#42)
    @MainActor func findLightboxBackdrops(_ view:NSView)->[LightboxBackdropNSView] {
     var found=[LightboxBackdropNSView]()
     if let backdrop=view as? LightboxBackdropNSView {found.append(backdrop)}
     for sub in view.subviews {found += findLightboxBackdrops(sub)}
     return found
    }
    var draftLightboxOpened=false
    var draftLightboxEscDismissed=false
    if let stagedDraft=self.store.draftAttachments.first {
     self.store.openLightbox(draftAttachment:stagedDraft)
     try? await Task.sleep(for:.milliseconds(150))
     self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
     let backdrops=self.panel.contentView.map(findLightboxBackdrops) ?? []
     let extraWindows=NSApp.windows.filter{$0 !== self.panel && $0.isVisible}
     draftLightboxOpened=self.store.lightboxImage?.id == stagedDraft.id &&
      backdrops.first?.attachmentId == stagedDraft.id &&
      extraWindows.isEmpty && self.panel.isKeyWindow
     if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {
      content.cacheDisplay(in:content.bounds,to:bitmap)
      try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/lightbox-panel.png"))
     }
     let escConsumed:Bool={
      guard let esc=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:self.panel.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53) else {return false}
      return self.handlePanelKeyDown(esc) == nil
     }()
     try? await Task.sleep(for:.milliseconds(150))
     self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
     let backdropsAfterEsc=self.panel.contentView.map(findLightboxBackdrops) ?? []
     let composerAfterLightboxEsc=self.panel.contentView.flatMap(composerIn)
     draftLightboxEscDismissed=escConsumed && self.store.lightboxImage == nil &&
      backdropsAfterEsc.isEmpty && self.panel.isVisible && self.panel.isKeyWindow &&
      composerAfterLightboxEsc != nil && self.panel.firstResponder === composerAfterLightboxEsc
    }
    let transcriptLightboxOpened=self.store.openLightbox(attachment:validSavedAttachment)
    try? await Task.sleep(for:.milliseconds(150))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let transcriptBackdrops=self.panel.contentView.map(findLightboxBackdrops) ?? []
    let transcriptLightboxMounted=transcriptLightboxOpened && transcriptBackdrops.first?.attachmentId == validSavedAttachment.id
    if let backdrop=transcriptBackdrops.first,
       let click=NSEvent.mouseEvent(with:.leftMouseDown,location:NSPoint(x:8,y:8),modifierFlags:[],timestamp:0,windowNumber:self.panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1) {
     backdrop.mouseDown(with:click)
    }
    try? await Task.sleep(for:.milliseconds(100))
    self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
    let transcriptLightboxBackdropDismissed=self.store.lightboxImage == nil &&
     (self.panel.contentView.map(findLightboxBackdrops) ?? []).isEmpty
    check("In-panel image lightbox opens for composer and transcript thumbnails without extra windows and dismisses on Esc or outside click",
          draftLightboxOpened && draftLightboxEscDismissed && transcriptLightboxMounted && transcriptLightboxBackdropDismissed)

    let savedCopyClipboard=NSPasteboard.general.string(forType:.string)
    let textWithImageMsg=ChatMessage(id:"u-copy-text",role:"user",text:"Here is a screenshot.",attachments:[validSavedAttachment])
    let imageOnlyMsg=ChatMessage(id:"u-copy-img",role:"user",text:"",attachments:[validSavedAttachment])
    let copiedTextOK=NativeActions.copyMessage(textWithImageMsg,loadAttachmentData:{self.store.loadAttachmentData(for:$0)}) &&
     NSPasteboard.general.string(forType:.string) == "Here is a screenshot." &&
     NSPasteboard.general.data(forType:.png) == nil
    let copiedImageOK=NativeActions.copyMessage(imageOnlyMsg,loadAttachmentData:{self.store.loadAttachmentData(for:$0)}) &&
     NSPasteboard.general.string(forType:.string) == nil &&
     NSPasteboard.general.data(forType:.png) != nil &&
     NSImage(pasteboard:.general) != nil
    if let savedCopyClipboard {NativeActions.copy(savedCopyClipboard)} else {NSPasteboard.general.clearContents()}
    check("Message Copy button copies text when present and copies first image for image-only user messages",
          copiedTextOK && copiedImageOK)

    let beforeSendCount=self.store.fixtureCommands.count
    self.store.send()
    let sentImageOnly:Bool={
     guard self.store.fixtureCommands.count == beforeSendCount+1,
           case let .send(text,attachments,_,_)=self.store.fixtureCommands.last else {return false}
     return text.isEmpty && attachments.count == 1 && self.store.draftAttachments.isEmpty
    }()
    self.store.pickImageFiles=nil
    self.store.stateURL=savedSmokeStateURL
    check("Composer attach button stages normalized images via injectable hook, shows skip notice, and sends image-only message",
          attachButtonReady && stagedAndNoticed && sentImageOnly)
    check("Transcript renders missing image attachment as Image unavailable placeholder",hasUnavailableLabel)

    // Paste (⌘V) precedence & drag-and-drop staging smoke checks (#38)
    @MainActor func findComposerTextView(_ view:NSView)->ComposerTextView? {
     if let tv=view as? ComposerTextView {return tv}
     for sub in view.subviews {if let found=findComposerTextView(sub) {return found}}
     return nil
    }
    let smokePNGData=(try? Data(contentsOf:smokePNGURL)) ?? Data()
    self.store.draft=""
    self.store.draftAttachments=[]
    self.store.attachmentNotice=nil
    try? await Task.sleep(for:.milliseconds(50))
    self.panel.contentView?.layoutSubtreeIfNeeded()

    let composerTextView=self.panel.contentView.flatMap(findComposerTextView)
    let savedPasteboardString=NSPasteboard.general.string(forType:.string)
    var pasteImageOverCompanionOK=false
    var pasteFinderFileOverNameOK=false
    var pastePlainTextFallbackOK=false
    if let composerTextView,!smokePNGData.isEmpty {
     let pb=NSPasteboard.general
     let pasteMenuItem=NSMenuItem(title:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")

     // 1. Clipboard image data + companion browser URL/text -> attaches image without pasting text
     pb.clearContents()
     let browserItem=NSPasteboardItem()
     browserItem.setData(smokePNGData,forType:.png)
     browserItem.setString("https://example.com/smoke.png",forType:.URL)
     browserItem.setString("https://example.com/smoke.png",forType:.string)
     pb.writeObjects([browserItem])
     let validatesImagePaste=composerTextView.validateUserInterfaceItem(pasteMenuItem)
     composerTextView.paste(nil)
     try? await Task.sleep(for:.milliseconds(50))
     pasteImageOverCompanionOK=validatesImagePaste && self.store.draftAttachments.count == 1 && composerTextView.string.isEmpty && self.store.draft.isEmpty

     // 2. Finder-copied image file URL + companion filename -> attaches image without pasting filename
     pb.clearContents()
     let finderItem=NSPasteboardItem()
     finderItem.setString(smokePNGURL.absoluteString,forType:.fileURL)
     finderItem.setString("smoke.png",forType:.string)
     pb.writeObjects([finderItem])
     composerTextView.paste(nil)
     try? await Task.sleep(for:.milliseconds(50))
     pasteFinderFileOverNameOK=self.store.draftAttachments.count == 2 && composerTextView.string.isEmpty && self.store.draft.isEmpty

     // 3. Plain text clipboard -> delegates to super.paste and inserts text normally
     pb.clearContents()
     pb.setString("Pasted plain text",forType:.string)
     composerTextView.paste(nil)
     try? await Task.sleep(for:.milliseconds(50))
     pastePlainTextFallbackOK=composerTextView.string == "Pasted plain text" && self.store.draftAttachments.count == 2

     pb.clearContents()
     if let savedPasteboardString {pb.setString(savedPasteboardString,forType:.string)}
    }
    check("Composer paste: prioritizes clipboard image data and Finder image URL over companion text",
          pasteImageOverCompanionOK && pasteFinderFileOverNameOK)
    check("Composer paste: falls through to plain text when clipboard has no image",
          pastePlainTextFallbackOK)

    self.store.draft=""
    self.store.draftAttachments=[]
    self.store.attachmentNotice=nil
    var panelDropOK=false
    var composerDropOK=false
    if let panelDropView=self.panel.contentView as? PanelDropHostingView<PanelView>,
       let composerTextView,!smokePNGData.isEmpty {
     let dropImgItem=NSPasteboardItem()
     dropImgItem.setString(smokePNGURL.absoluteString,forType:.fileURL)
     let dropBadItem=NSPasteboardItem()
     dropBadItem.setString(smokeBadURL.absoluteString,forType:.fileURL)

     let panelEntered=panelDropView.handleDropEntered(items:[dropImgItem,dropBadItem]) == .copy && self.store.isDropTargeted
     let panelPerformed=panelDropView.handlePerformDrop(items:[dropImgItem,dropBadItem])
     panelDropOK=panelEntered && panelPerformed && !self.store.isDropTargeted && self.store.draftAttachments.count == 1 && (self.store.attachmentNotice?.contains("unsupported") == true)

     let dropDataItem=NSPasteboardItem()
     dropDataItem.setData(smokePNGData,forType:.png)
     let composerEntered=composerTextView.handleDropEntered(items:[dropDataItem]) == .copy && self.store.isDropTargeted
     let composerPerformed=composerTextView.handlePerformDrop(items:[dropDataItem])
     composerDropOK=composerEntered && composerPerformed && !self.store.isDropTargeted && self.store.draftAttachments.count == 2
    }
    self.store.draft=""
    self.store.draftAttachments=[]
    self.store.attachmentNotice=nil
    check("Panel and composer drag-and-drop stage valid images, toggle drop feedback, and show skip notice for mixed drops",
          panelDropOK && composerDropOK)

    let linkFixtures=[
     ("single-line","Read the [example source](https://example.com) here."),
     ("wrapped","A **bold** introduction with *emphasis* and `inline code` before a link. "+String(repeating:"More prose before the source. ",count:6)+"[A long example source label that wraps across multiple lines and keeps every visible word clickable](https://example.com)"),
     ("heading","## A [heading source](https://example.com)\n\nPlain prose below the heading.")
    ]
    for width in [580.0,790.0] {
     self.panel.setContentSize(NSSize(width:width,height:740))
     for (name,text) in linkFixtures {
      self.store.session.receive(BridgeEvent(type:"ready",messages:[ChatMessage(id:"link-fixture",role:"assistant",text:text)]))
      try? await Task.sleep(for:.milliseconds(100))
      self.panel.contentView?.layoutSubtreeIfNeeded();self.panel.displayIfNeeded()
      check("Link hover matches \(name) text at width \(Int(width))",renderedLinkHoverMatches())
     }
    }
    let errorNotice="OpenRouter request failed (HTTP 400). "+String(repeating:"The provider rejected a request parameter. ",count:12)+"Diagnostic end marker."
    self.store.session.receive(BridgeEvent(type:"error",message:errorNotice))
    self.show()
    try? await Task.sleep(for:.milliseconds(100))
    self.panel.contentView?.layoutSubtreeIfNeeded()
    check("Error state omits Reconnect and Resend buttons",!hasRenderedControl(named:["Reconnect","Resend"],in:self.panel))
    if let content=self.panel.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/error-panel.png"))}
    let notice=self.panel.flatMap{accessibleElements($0).first{($0.accessibilityValue() as? String) == errorNotice}}
    if let notice {
     // SwiftUI's virtual buttons are absent from in-process AX children. Send
     // mouse events only to this fixture window, at the screenshot-verified
     // Details position (100 points from right edge beside Retry, or 46 points when alone).
     let detailsOffset:CGFloat=self.store.session.canRetry ? 100 : 46
     let screen=NSPoint(x:self.panel.frame.maxX-detailsOffset,y:notice.accessibilityFrame().midY)
     let point=self.panel.convertPoint(fromScreen:screen)
     for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
      if let event=NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:self.panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:0) {self.panel.sendEvent(event)}
     }
     try? await Task.sleep(for:.milliseconds(150))
    }
    let errorWindows=NSApp.windows.filter{$0 !== self.panel && $0.isVisible}
    check("Error details open without dismissing chat",self.panel.isVisible && !errorWindows.isEmpty)
    check("Error details include complete selectable provider message",errorWindows.flatMap{accessibleElements($0)}.contains{($0.accessibilityValue() as? String) == errorNotice})
    for window in errorWindows {
     if let content=window.contentView,let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds) {content.cacheDisplay(in:content.bounds,to:bitmap);try? bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path+"/error-details.png"))}
    }
    let failures=checks.filter{($0["passed"] as? Bool) != true}.count
    let report:[String:Any]=["checks":checks,"passed":checks.count-failures,"failed":failures,"note":"Fixture UI harness. Does not verify physical hotkey, Space switches, login-item changes, or live response rendering." ]
    if let data=try? JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]) {try? data.write(to:URL(fileURLWithPath:path+"/report.json"))}
    self.hotkey.remove();exit(failures == 0 ? 0 : 1)
   }
  } catch {FileHandle.standardError.write(Data("UI smoke fixture failed: \(error)\n".utf8));exit(1)}
 }
}
