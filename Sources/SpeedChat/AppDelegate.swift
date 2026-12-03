import AppKit
import SwiftUI
import ChatCore

@MainActor final class FloatingPanel:NSPanel {
 override var canBecomeKey:Bool {true}
 override var canBecomeMain:Bool {true}
}
@MainActor final class AppDelegate:NSObject,NSApplicationDelegate,NSWindowDelegate {
 let store=ChatStore()
 let preferences=Preferences()
 let scroll=TranscriptScroll()
 let hotkey=GlobalHotKey()
 var panel:FloatingPanel!
 var windowCoordinator:WindowCoordinator!
 var settingsWindow:NSWindow?
 var aboutWindow:NSWindow?
 var statusItem:NSStatusItem?
 var keyMonitor:Any?
 let fixture=CommandLine.arguments.contains("--ui-smoke")
 func applicationDidFinishLaunching(_ notification:Notification) {
  NSApp.setActivationPolicy(.accessory)
  if fixture && CommandLine.arguments.contains("--dark") {NSApp.appearance=NSAppearance(named:.darkAqua)}
  store.fixtureMode=fixture
  applyPreferences()
  panel=FloatingPanel(contentRect:NSRect(x:0,y:0,width:790,height:740),styleMask:[.titled,.closable,.resizable,.fullSizeContentView,.nonactivatingPanel],backing:.buffered,defer:false)
  panel.title="SpeedChat";panel.titleVisibility = .hidden;panel.titlebarAppearsTransparent=true
  panel.isFloatingPanel=false;panel.level = .normal;panel.hidesOnDeactivate=false;panel.isReleasedWhenClosed=false
  panel.collectionBehavior=WindowCoordinator.panelCollectionBehavior;panel.minSize=NSSize(width:580,height:480)
  panel.delegate=self
  let hostingView=PanelDropHostingView(rootView:PanelView(store:store,preferences:preferences,scroll:scroll,settings:{[weak self] in self?.showSettings()},dismiss:{[weak self] in self?.hide()}))
  hostingView.canAcceptDrop={ [weak self] in !(self?.store.showingHistory ?? true) }
  hostingView.onDropTargetChanged={ [weak self] active in self?.store.setDropTargeted(active,source:.panel) }
  hostingView.onAttachImages={ [weak self] payload in self?.store.attachPasteboardPayload(payload) }
  panel.contentView=hostingView
  windowCoordinator=WindowCoordinator(
   workspace:AppKitWindowWorkspace(
    panel:panel,
    secondaryWindow:{ [weak self] kind in
     switch kind {
     case .settings:self?.settingsWindow
     case .about:self?.aboutWindow
     }
    },
    focusComposer:{ [weak self] in self?.focusComposer() }
   ),
   onShow:{ [weak self] in self?.store.show() },
   onHide:{ [weak self] in self?.store.hide() },
   onNewChat:{ [weak self] in self?.store.newChat() },
   onShowHistory:{ [weak self] in self?.store.openHistory() }
  )
  store.shouldFocusComposer={ [weak self] in self?.windowCoordinator.canFocusComposerOnActiveSpace() ?? false }
  if !fixture {panel.setFrameAutosaveName("SpeedChat.Panel");if !panel.setFrameUsingName("SpeedChat.Panel") {panel.center()}} else {panel.center()}
  hotkey.action={ [weak self] in self?.toggleFromHotKey() }
  preferences.updateHotkey={ [weak self] binding in try self?.hotkey.register(binding) }
  preferences.reloadConfig={ [weak self] in
   guard let self else {return}
   self.store.reloadConfig()
   self.resizeSettingsWindow()
  }
  preferences.countSavedHistory={ [weak self] in self?.store.countSavedHistory() ?? 0 }
  preferences.countExpiredHistory={ [weak self] policy in self?.store.countExpiredHistory(for:policy) ?? 0 }
  preferences.isChatBusy={ [weak self] in self?.store.session.busy ?? false }
  preferences.applyHistoryRetention={ [weak self] policy in self?.store.applyHistoryRetention(policy) }
  preferences.clearAllHistory={ [weak self] in self?.store.clearAllHistory() }
  preferences.onLayoutChanged={ [weak self] in self?.resizeSettingsWindow() }
  store.onHistoryChanged={ [weak self] in self?.preferences.refreshHistoryCount() }
  createMainMenu()
  if !fixture {do {try hotkey.register(preferences.hotkey)} catch {preferences.error=error.localizedDescription};createMenu()}
  keyMonitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
   self?.handlePanelKeyDown(event) ?? event
  }
  show()
  if fixture {Task { @MainActor in try? await Task.sleep(for:.milliseconds(700));await self.runUISmoke() }}
 }
 func handlePanelKeyDown(_ event:NSEvent) -> NSEvent? {
  guard panel.isKeyWindow,panel.attachedSheet == nil,store.pendingDeleteEntry == nil,!(panel.firstResponder is RecorderButton) else {return event}
  switch KeyboardPolicy.action(
   code:event.keyCode,
   modifiers:event.modifierFlags.chatModifiers,
   streaming:store.session.streaming,
   showingHistory:store.showingHistory,
   showingLightbox:store.lightboxImage != nil
  ) {
  case .dismissLightbox:store.dismissLightbox();return nil
  case .toggleHistory:store.toggleHistory();return nil
  case .closeHistory:store.closeHistory();return nil
  case .historyUp:store.moveHistorySelection(-1);return nil
  case .historyDown:store.moveHistorySelection(1);return nil
  case .historyOpen:store.openSelectedHistoryConversation();return nil
  case .historyDelete:return store.requestDeleteSelectedHistoryConversation() ? nil : event
  case .newChat:store.newChat();return nil
  case .stop:store.interrupt();return nil
  case .dismiss:hide();return nil
  case .pageUp:scroll.page(-1);return nil
  case .pageDown:scroll.page(1);return nil
  default:return event
  }
 }
 func applyPreferences() {
  store.developerMetrics=preferences.metrics
  store.historyRetention=preferences.historyRetention
 }
 func resizeSettingsWindow() {
  if let hosting=settingsWindow?.contentView {
   hosting.layoutSubtreeIfNeeded()
   settingsWindow?.setContentSize(hosting.fittingSize)
  }
 }
 func createMainMenu() {
  let mainMenu=NSMenu()
  let appItem=NSMenuItem();mainMenu.addItem(appItem)
  let appMenu=NSMenu()
  let settingsItem=NSMenuItem(title:"Settings…",action:#selector(showSettings),keyEquivalent:",");settingsItem.target=self;appMenu.addItem(settingsItem)
  appMenu.addItem(.separator())
  let closeItem=NSMenuItem(title:"Close Window",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w");appMenu.addItem(closeItem)
  let quitItem=NSMenuItem(title:"Quit SpeedChat",action:#selector(quit),keyEquivalent:"q");quitItem.target=self;appMenu.addItem(quitItem)
  appItem.submenu=appMenu

  let editItem=NSMenuItem();mainMenu.addItem(editItem)
  let editMenu=NSMenu(title:"Edit")
  editMenu.addItem(withTitle:"Undo",action:Selector(("undo:")),keyEquivalent:"z")
  let redo=editMenu.addItem(withTitle:"Redo",action:Selector(("redo:")),keyEquivalent:"Z")
  redo.keyEquivalentModifierMask=[.command,.shift]
  editMenu.addItem(.separator())
  editMenu.addItem(withTitle:"Cut",action:#selector(NSText.cut(_:)),keyEquivalent:"x")
  editMenu.addItem(withTitle:"Copy",action:#selector(NSText.copy(_:)),keyEquivalent:"c")
  editMenu.addItem(withTitle:"Paste",action:#selector(NSText.paste(_:)),keyEquivalent:"v")
  editMenu.addItem(withTitle:"Select All",action:#selector(NSText.selectAll(_:)),keyEquivalent:"a")
  editItem.submenu=editMenu
  NSApp.mainMenu=mainMenu
 }
 static let statusMenuSpec:[(title:String,action:Selector,key:String)]=[
  ("Show SpeedChat",#selector(showFromMenu),""),
  ("New Chat",#selector(newChat),"n"),
  ("History",#selector(showHistory),"k"),
  ("Settings…",#selector(showSettings),","),
  ("About SpeedChat",#selector(showAbout),""),
  ("Quit SpeedChat",#selector(quit),"q")
 ]
 func createMenu() {
  statusItem=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
  let menuIcon:NSImage?={
   if let img=Bundle.main.image(forResource:"MenuBarIcon") {return img}
   let devPath=URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("resources/MenuBarIcon@2x.png").path
   return NSImage(contentsOfFile:devPath)
  }()
  if let menuIcon {
   menuIcon.size=NSSize(width:22,height:18)
   menuIcon.isTemplate=true
   statusItem?.button?.image=menuIcon
   statusItem?.button?.setAccessibilityLabel("SpeedChat")
  } else {
   statusItem?.button?.image=NSImage(systemSymbolName:"bubble.left.and.bubble.right",accessibilityDescription:"SpeedChat")
  }
  let menu=NSMenu()
  for spec in Self.statusMenuSpec {
   if spec.action == #selector(quit) {menu.addItem(.separator())}
   let item=NSMenuItem(title:spec.title,action:spec.action,keyEquivalent:spec.key);item.target=self;menu.addItem(item)
  }
  statusItem?.menu=menu
 }
 @objc func showFromMenu() {windowCoordinator.showPanel()}
 func toggleFromHotKey() {windowCoordinator.togglePanelFromHotKey()}
 func show() {windowCoordinator.showPanel()}
 private func focusComposer() {
  func find(_ view:NSView)->ComposerTextView? {
   if let composer=view as? ComposerTextView {return composer}
   return view.subviews.lazy.compactMap(find).first
  }
  if let composer=panel.contentView.flatMap(find) {
   composer.isEditable=true
   panel.makeFirstResponder(composer)
  }
 }
 func hide() {windowCoordinator.hidePanel()}
 @objc func newChat() {windowCoordinator.newChatFromMenu()}
 @objc func showHistory() {windowCoordinator.showHistoryFromMenu()}
 @objc func showSettings() {
  preferences.refreshLogin()
  preferences.refreshHistoryCount()
  if settingsWindow == nil {
   let hosting=NSHostingView(rootView:SettingsView(preferences:preferences))
   hosting.layoutSubtreeIfNeeded()
   let size=hosting.fittingSize
   let window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable],backing:.buffered,defer:false)
   window.title="SpeedChat Settings";window.isReleasedWhenClosed=false;window.collectionBehavior=WindowCoordinator.secondaryWindowCollectionBehavior;window.contentView=hosting;window.setContentSize(size);window.center();settingsWindow=window
  } else if let hosting=settingsWindow?.contentView {
   hosting.layoutSubtreeIfNeeded();settingsWindow?.setContentSize(hosting.fittingSize)
  }
  windowCoordinator.showSecondaryWindow(.settings)
 }
 @objc func showAbout() {
  if aboutWindow == nil {
   let hosting=NSHostingView(rootView:AboutView(info:.current()))
   hosting.layoutSubtreeIfNeeded()
   let size=hosting.fittingSize
   let window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable],backing:.buffered,defer:false)
   window.title="About SpeedChat";window.isReleasedWhenClosed=false;window.isRestorable=false;window.collectionBehavior=WindowCoordinator.secondaryWindowCollectionBehavior;window.contentView=hosting;window.setContentSize(size);window.center();aboutWindow=window
  }
  windowCoordinator.showSecondaryWindow(.about)
 }
 @objc func quit() {NSApp.terminate(nil)}
 func windowShouldClose(_ sender:NSWindow)->Bool {if sender === panel {hide();return false};return true}
 func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
  windowCoordinator?.stop()
  hotkey.remove();if let keyMonitor {NSEvent.removeMonitor(keyMonitor)}
  store.quit {Task { @MainActor in NSApp.reply(toApplicationShouldTerminate:true) }}
  return .terminateLater
 }
}
