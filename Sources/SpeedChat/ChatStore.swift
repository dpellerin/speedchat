import AppKit
import SwiftUI
import ChatCore

struct ComposerDraft: Equatable {
 var text:String=""
 var attachments:[DraftImageAttachment]=[]
 var isEmpty:Bool {text.isEmpty && attachments.isEmpty}
}

struct LightboxImage: Equatable {
 let id:String
 let data:Data
 let mediaType:String
 let width:Int
 let height:Int
}

enum DropTargetSource: Hashable {
 case panel
 case composer
}

@MainActor final class ChatStore: ObservableObject {
 @Published var session=ChatSession()
 @Published var draft=""
 @Published var draftAttachments=[DraftImageAttachment]()
 @Published var attachmentNotice:String?
 @Published var lightboxImage:LightboxImage?
 @Published var isDropTargeted=false
 @Published var composerHeight:CGFloat=48
 @Published var focusToken=0
 @Published var followBottom=true
 @Published var developerMetrics=false
 @Published var readyMs:Double=0
 @Published var coldStarts=0
 @Published var warmReopens=0
 @Published var showingHistory=false
 @Published var historyQuery=""
 @Published var historyEntries=[HistoryEntry]()
 @Published var selectedHistoryIndex=0
 @Published var historyFocusToken=0
 @Published var pendingDeleteEntry:HistoryEntry?
 var hasActiveHistoryQuery:Bool {!historyQuery.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
 var canSendDraft:Bool {session.canSend && (!draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !draftAttachments.isEmpty)}
 private var activeConversationDeletedInHistory=false
 private var activeDropSources=Set<DropTargetSource>()
 private var draftsByConversation=[String:ComposerDraft]()
 private var blankDraft=ComposerDraft()
 private var pendingAttachmentData=[String:Data]()
 var bridge:(any ChatBackend)?
 private let makeBridge:()->any ChatBackend
 private var teardown:Task<Void,Never>?
 private var quitting=false
 var eventTask:Task<Void,Never>?
 private var eventContinuation:AsyncStream<BridgeEvent>.Continuation?
 var generation=0
 var hiddenAt:Date?
 var idleTimer:Timer?
 var startedAt=Date()
 var historyRetention:HistoryRetention = .defaultPolicy
 var stateURL:URL?
 var environment:[String:String]=ProcessInfo.processInfo.environment
 var now:@Sendable ()->Date=Date.init
 var fixtureMode=false
 var fixtureCommands=[BridgeCommand]()
 var fixtureStatusNotice=""
 var fixtureHistoryEmptyTitle=""
 var fixtureUnavailableAttachmentIds=Set<String>()
 var pickImageFiles:(()->[URL])?
 var changed:(()->Void)?
 var onHistoryChanged:(()->Void)?
 var shouldFocusComposer:()->Bool={true}
 init(makeBridge:@escaping ()->any ChatBackend={BridgeProcess()}) {self.makeBridge=makeBridge}
 func show() {
  hiddenAt=nil;idleTimer?.invalidate();idleTimer=nil
  if bridge != nil {warmReopens += 1} else if !fixtureMode {connect()}
  if !showingHistory {focusToken += 1}
 }
 func hide() {
  showingHistory=false;historyQuery="";pendingDeleteEntry=nil;lightboxImage=nil;clearDropTarget()
  resetDeletedActiveConversationIfNeeded()
  hiddenAt=Date();scheduleIdle()
 }
 private func resetDeletedActiveConversationIfNeeded() {
  guard activeConversationDeletedInHistory else {return}
  activeConversationDeletedInHistory=false
  draft="";draftAttachments=[];attachmentNotice=nil;blankDraft=ComposerDraft();followBottom=true
  if session.conversationId != nil || !session.messages.isEmpty {
   let event=session.phase == .unconfigured
    ? BridgeEvent(type:"unconfigured",conversationId:nil,messages:[],models:[],model:session.selectedModel,notice:session.notice,clearedActiveConversation:true)
    : BridgeEvent(type:"ready",conversationId:nil,messages:[],models:session.models,model:session.selectedModel,notice:"New chat",clearedActiveConversation:true)
   session.receive(event);changed?()
  }
 }
 private func scheduleIdle() {
  idleTimer?.invalidate()
  idleTimer=Timer.scheduledTimer(withTimeInterval:15,repeats:true) { [weak self] _ in Task { @MainActor in
   guard let self,let hidden=self.hiddenAt else {return}
   if self.session.shouldStopIdle(hidden:true,elapsed:Date().timeIntervalSince(hidden)) {self.stop()}
  }}
 }
 func connect() {
  guard !quitting else {return}
  showingHistory=false;historyQuery="";pendingDeleteEntry=nil;lightboxImage=nil;activeConversationDeletedInHistory=false
  stop();session.connecting()
  guard let teardown else {startBridge();return}
  let current=generation
  Task { [weak self] in
   await teardown.value
   guard let self,self.generation == current else {return}
   self.teardown=nil
   self.startBridge()
  }
 }
 private func startBridge() {
  startedAt=Date();coldStarts += 1
  let current=generation
  let backend=makeBridge();bridge=backend
  let (events,continuation)=AsyncStream<BridgeEvent>.makeStream()
  eventContinuation=continuation
  eventTask=Task { @MainActor [weak self] in
   for await event in events {
    guard let self,!Task.isCancelled,self.generation == current else {return}
    self.receive(event)
   }
  }
  let options=ChatClientOptions(
   stateURL:stateURL,
   env:environment,
   now:now,
   historyRetention:historyRetention
  )
  backend.start(options:options) {event in
   continuation.yield(event)
  }
 }
 func receive(_ event:BridgeEvent) {
  if event.type == "history" {
   if let removedIds=event.removedConversationIds {
    for removedId in removedIds {draftsByConversation.removeValue(forKey:removedId)}
   }
   if let eventQuery=event.query,eventQuery != historyQuery {
    if event.clearedActiveConversation != nil {onHistoryChanged?()}
    return
   }
   historyEntries=event.history ?? []
   selectedHistoryIndex=historyEntries.isEmpty ? 0 : min(max(selectedHistoryIndex,0),historyEntries.count-1)
   if event.clearedActiveConversation != nil && (event.query ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
    let survivingIds=Set(historyEntries.map(\.id))
    draftsByConversation=draftsByConversation.filter {survivingIds.contains($0.key)}
   }
   changed?()
   onHistoryChanged?()
   return
  }
  if event.type == "ready" || event.type == "unconfigured" {
   pendingAttachmentData.removeAll()
   if event.clearedActiveConversation == true {
    if let oldId=session.conversationId {draftsByConversation.removeValue(forKey:oldId)}
    draft="";draftAttachments=[];attachmentNotice=nil;lightboxImage=nil;blankDraft=ComposerDraft();followBottom=true;activeConversationDeletedInHistory=false
   } else if event.conversationId == nil {
    activeConversationDeletedInHistory=false
   }
   if event.type == "ready" {
    if session.phase == .connecting {readyMs=Date().timeIntervalSince(startedAt)*1000}
   }
   if shouldFocusComposer() && !showingHistory {focusToken += 1}
  }
  session.receive(event);changed?()
  if event.type == "done" {
   if session.conversationId != nil {pendingAttachmentData.removeAll()}
   onHistoryChanged?()
   if shouldFocusComposer() && !showingHistory {focusToken += 1}
  } else if event.type == "ready" || event.type == "unconfigured" {
   onHistoryChanged?()
  }
 }
 func stop(completion:(()->Void)?=nil) {
  generation += 1;eventContinuation?.finish();eventContinuation=nil;eventTask?.cancel();eventTask=nil;idleTimer?.invalidate();idleTimer=nil
  if let outgoing=bridge {
   bridge=nil
   let (closed,signal)=AsyncStream<Void>.makeStream()
   outgoing.close {signal.finish()}
   teardown=Task {for await _ in closed {}}
  }
  guard let completion else {return}
  if let teardown {Task {await teardown.value;completion()}}
  else {completion()}
 }
 func quit(completion:@escaping ()->Void) {
  quitting=true
  stop(completion:completion)
 }
 func command(_ value:BridgeCommand) {if fixtureMode {fixtureCommands.append(value)} else {bridge?.send(value)}}
 private func currentDraftSnapshot() -> ComposerDraft {
  ComposerDraft(text:draft,attachments:draftAttachments)
 }
 private func applyDraft(_ value:ComposerDraft) {
  draft=value.text
  draftAttachments=value.attachments
  attachmentNotice=nil
 }
 private func saveDraftForCurrentConversation() {
  let snapshot=currentDraftSnapshot()
  if let id=session.conversationId {
   if snapshot.isEmpty {draftsByConversation.removeValue(forKey:id)}
   else {draftsByConversation[id]=snapshot}
  } else {
   blankDraft=snapshot
  }
 }
 func attachImageFiles(_ urls:[URL]) {
  guard !urls.isEmpty else {return}
  let result=ImageAttachmentNormalizer.normalizeBatch(fileURLs:urls,existingCount:draftAttachments.count)
  if !result.accepted.isEmpty {
   draftAttachments.append(contentsOf:result.accepted)
  }
  attachmentNotice=result.notice
 }
 func attachImageData(_ items:[Data]) {
  guard !items.isEmpty else {return}
  let result=ImageAttachmentNormalizer.normalizeBatch(dataItems:items,existingCount:draftAttachments.count)
  if !result.accepted.isEmpty {
   draftAttachments.append(contentsOf:result.accepted)
  }
  attachmentNotice=result.notice
 }
 func attachPasteboardPayload(_ payload:PasteboardImagePayload) {
  guard !payload.isEmpty else {return}
  if payload.imageData.isEmpty {
   attachImageFiles(payload.fileURLs)
   return
  }
  if payload.fileURLs.isEmpty {
   attachImageData(payload.imageData)
   return
  }
  let existing=draftAttachments.count
  let fileResult=ImageAttachmentNormalizer.normalizeBatch(fileURLs:payload.fileURLs,existingCount:existing)
  let dataResult=ImageAttachmentNormalizer.normalizeBatch(
   dataItems:payload.imageData,
   existingCount:existing+fileResult.accepted.count
  )
  let combined=ImageAttachmentBatchResult(
   accepted:fileResult.accepted+dataResult.accepted,
   skippedUnsupported:fileResult.skippedUnsupported+dataResult.skippedUnsupported,
   skippedCorrupt:fileResult.skippedCorrupt+dataResult.skippedCorrupt,
   skippedOversized:fileResult.skippedOversized+dataResult.skippedOversized,
   skippedOverLimit:fileResult.skippedOverLimit+dataResult.skippedOverLimit
  )
  if !combined.accepted.isEmpty {
   draftAttachments.append(contentsOf:combined.accepted)
  }
  attachmentNotice=combined.notice
 }
 func setDropTargeted(_ targeted:Bool,source:DropTargetSource) {
  if targeted {
   activeDropSources.insert(source)
  } else {
   activeDropSources.remove(source)
  }
  let next = !activeDropSources.isEmpty
  if isDropTargeted != next {
   isDropTargeted=next
  }
 }
 func clearDropTarget() {
  activeDropSources.removeAll()
  if isDropTargeted {
   isDropTargeted=false
  }
 }
 func attachImagesFromFilePicker() {
  if let pickImageFiles {
   attachImageFiles(pickImageFiles())
   return
  }
  let panel=NSOpenPanel()
  panel.title="Attach Images"
  panel.allowsMultipleSelection=true
  panel.canChooseDirectories=false
  panel.canChooseFiles=true
  panel.allowedContentTypes=ImageAttachmentLimits.supportedContentTypes
  if panel.runModal() == .OK {
   attachImageFiles(panel.urls)
  }
 }
 func removeDraftAttachment(id:String) {
  draftAttachments.removeAll {$0.id == id}
  if lightboxImage?.id == id {lightboxImage=nil}
  attachmentNotice=nil
 }
 func dismissAttachmentNotice() {
  attachmentNotice=nil
 }
 func openLightbox(draftAttachment:DraftImageAttachment) {
  guard NSImage(data:draftAttachment.data) != nil else {return}
  lightboxImage=LightboxImage(
   id:draftAttachment.id,
   data:draftAttachment.data,
   mediaType:draftAttachment.mediaType,
   width:draftAttachment.width,
   height:draftAttachment.height
  )
 }
 @discardableResult
 func openLightbox(attachment:ImageAttachment) -> Bool {
  guard let data=loadAttachmentData(for:attachment),NSImage(data:data) != nil else {return false}
  lightboxImage=LightboxImage(
   id:attachment.id,
   data:data,
   mediaType:attachment.mediaType,
   width:attachment.width,
   height:attachment.height
  )
  return true
 }
 func dismissLightbox() {
  guard lightboxImage != nil else {return}
  lightboxImage=nil
  if shouldFocusComposer() && !showingHistory {focusToken += 1}
 }
 func loadAttachmentData(for attachment:ImageAttachment) -> Data? {
  if let cached=pendingAttachmentData[attachment.id] {
   return cached
  }
  guard let cid=session.conversationId else {return nil}
  return StateStore.loadAttachmentData(conversationId:cid,attachment:attachment,stateURL:stateURL,env:environment)
 }
 func send() {
  let staged=draftAttachments
  let metadata=staged.map(\.metadata)
  guard let text=session.beginSend(draft,attachments:metadata),let id=session.messages.last?.id,
        let executionID=session.executionID else {return}
  for item in staged {pendingAttachmentData[item.id]=item.data}
  if let cid=session.conversationId {draftsByConversation.removeValue(forKey:cid)} else {blankDraft=ComposerDraft()}
  draft="";draftAttachments=[];attachmentNotice=nil;lightboxImage=nil;followBottom=true
  command(.send(text:text,attachments:staged,itemId:id,executionID:executionID))
 }
 func newChat() {
  guard session.beginNewChat() else {return}
  if let cid=session.conversationId {
   let snapshot=currentDraftSnapshot()
   if snapshot.isEmpty {draftsByConversation.removeValue(forKey:cid)}
   else {draftsByConversation[cid]=snapshot}
  }
  blankDraft=ComposerDraft();draft="";draftAttachments=[];attachmentNotice=nil;lightboxImage=nil;pendingAttachmentData.removeAll()
  showingHistory=false;historyQuery="";pendingDeleteEntry=nil;activeConversationDeletedInHistory=false;followBottom=true;command(.newChat)
 }
 func clearScrollTarget() {
  guard session.scrollTargetMessageId != nil else {return}
  session.clearScrollTarget()
 }
 @discardableResult
 func consumeScrollTarget() -> String? {
  guard session.scrollTargetMessageId != nil else {return nil}
  return session.consumeScrollTarget()
 }
 func openHistory() {
  guard session.canOpenHistory else {return}
  clearScrollTarget()
  lightboxImage=nil
  clearDropTarget()
  showingHistory=true
  historyQuery=""
  pendingDeleteEntry=nil
  activeConversationDeletedInHistory=false
  selectedHistoryIndex=0
  historyFocusToken += 1
  command(.listHistory())
 }
 func updateHistoryQuery(_ query:String) {
  guard showingHistory else {return}
  historyQuery=query
  selectedHistoryIndex=0
  command(.listHistory(query:query))
 }
 func clearHistoryQuery() {
  guard showingHistory else {return}
  updateHistoryQuery("")
  historyFocusToken += 1
 }
 func closeHistory() {
  guard showingHistory else {return}
  showingHistory=false
  lightboxImage=nil
  historyQuery=""
  pendingDeleteEntry=nil
  resetDeletedActiveConversationIfNeeded()
  if shouldFocusComposer() {focusToken += 1}
 }
 func toggleHistory() {
  if showingHistory {closeHistory()} else {openHistory()}
 }
 func moveHistorySelection(_ delta:Int) {
  guard showingHistory,!historyEntries.isEmpty else {return}
  selectedHistoryIndex=min(max(selectedHistoryIndex+delta,0),historyEntries.count-1)
 }
 func openSelectedHistoryConversation() {
  guard showingHistory,historyEntries.indices.contains(selectedHistoryIndex) else {return}
  let entry=historyEntries[selectedHistoryIndex]
  openHistoryConversation(id:entry.id,scrollToMessageId:hasActiveHistoryQuery ? entry.firstMatchingMessageId : nil)
 }
 func openHistoryConversation(id:String,scrollToMessageId:String?=nil) {
  guard session.canOpenHistory else {return}
  if id != session.conversationId {
   saveDraftForCurrentConversation()
   applyDraft(draftsByConversation[id] ?? ComposerDraft())
  }
  showingHistory=false
  lightboxImage=nil
  historyQuery=""
  pendingDeleteEntry=nil
  activeConversationDeletedInHistory=false
  followBottom=(scrollToMessageId == nil)
  let scrollTarget=scrollToMessageId.flatMap {$0.isEmpty ? nil : $0}
  command(.openConversation(conversationId:id,scrollToMessageId:scrollTarget))
 }
 @discardableResult
 func requestDeleteSelectedHistoryConversation() -> Bool {
  guard showingHistory,session.canOpenHistory,pendingDeleteEntry == nil,
        historyEntries.indices.contains(selectedHistoryIndex) else {return false}
  pendingDeleteEntry=historyEntries[selectedHistoryIndex]
  return true
 }
 func requestDeleteHistoryConversation(_ entry:HistoryEntry) {
  guard showingHistory,session.canOpenHistory else {return}
  pendingDeleteEntry=entry
 }
 func cancelDeleteHistoryConversation() {
  guard pendingDeleteEntry != nil else {return}
  pendingDeleteEntry=nil
  if showingHistory {historyFocusToken += 1}
 }
 private func performLocalHistoryMutation(
  reloadHistory:Bool=true,
  _ mutate:() throws -> Bool
 ) {
  guard let activeRemoved=try? mutate() else {return}
  if activeRemoved {
   let event=session.phase == .unconfigured
    ? BridgeEvent(type:"unconfigured",conversationId:nil,messages:[],models:[],model:session.selectedModel,notice:session.notice,clearedActiveConversation:true)
    : BridgeEvent(type:"ready",conversationId:nil,messages:[],models:session.models,model:session.selectedModel,notice:"New chat",clearedActiveConversation:true)
   receive(event)
  }
  let entries=reloadHistory
   ? ConversationHistory.search(StateStore.loadConversations(stateURL:stateURL,env:environment),query:historyQuery)
   : []
  receive(BridgeEvent(type:"history",history:entries,clearedActiveConversation:activeRemoved,query:reloadHistory ? historyQuery : nil))
 }
 func confirmDeleteHistoryConversation() {
  guard let entry=pendingDeleteEntry else {return}
  pendingDeleteEntry=nil
  guard session.canOpenHistory else {return}
  draftsByConversation.removeValue(forKey:entry.id)
  let deletingActive=entry.id == session.conversationId
  if deletingActive {
   draft="";draftAttachments=[];attachmentNotice=nil;blankDraft=ComposerDraft();pendingAttachmentData.removeAll();activeConversationDeletedInHistory=true
  }
  if bridge != nil || fixtureMode {
   command(.deleteConversation(conversationId:entry.id,query:historyQuery))
  } else {
   performLocalHistoryMutation {
    let deleted=try StateStore.deleteConversation(id:entry.id,now:now(),stateURL:stateURL,env:environment)
    return deletingActive || deleted.removedActive
   }
  }
  if showingHistory {historyFocusToken += 1}
 }
 func countSavedHistory()->Int {
  if fixtureMode {return historyEntries.count}
  return StateStore.countSavedConversations(stateURL:stateURL,env:environment)
 }
 func countExpiredHistory(for policy:HistoryRetention)->Int {
  if fixtureMode {
   let current=now()
   return historyEntries.filter {policy.isExpired(updatedAt:$0.updatedAt,relativeTo:current)}.count
  }
  return StateStore.countExpiredConversations(retention:policy,now:now(),stateURL:stateURL,env:environment)
 }
 func applyHistoryRetention(_ policy:HistoryRetention) {
  historyRetention=policy
  if bridge != nil || fixtureMode {
   command(.applyRetention(policy,query:historyQuery))
  } else {
   performLocalHistoryMutation {
    let pruned=try StateStore.pruneExpiredConversations(retention:policy,now:now(),stateURL:stateURL,env:environment)
    for removedId in pruned.removedIds {draftsByConversation.removeValue(forKey:removedId)}
    return session.conversationId.map {pruned.removedIds.contains($0)} ?? false
   }
  }
 }
 func clearAllHistory() {
  pendingDeleteEntry=nil
  activeConversationDeletedInHistory=false
  draftsByConversation.removeAll()
  draft="";draftAttachments=[];attachmentNotice=nil;blankDraft=ComposerDraft();pendingAttachmentData.removeAll()
  if bridge != nil || fixtureMode {
   command(.clearHistory)
  } else {
   performLocalHistoryMutation(reloadHistory:false) {
    let cleared=try StateStore.clearAllConversations(now:now(),stateURL:stateURL,env:environment)
    return session.conversationId != nil || !session.messages.isEmpty || cleared.removedActive
   }
  }
 }
 func selectModel(_ model:String) {guard session.beginModelChange(model) else {return};command(.selectModel(model))}
 func reloadConfig() {
  if bridge != nil {command(.reloadConfig)}
  else if !fixtureMode {connect()}
 }
 func interrupt() {
  guard session.streaming else {return}
  session.stopping()
  command(.interrupt(executionID:session.executionID))
 }
 func retry() {
  guard let itemId=session.beginRetry(),let executionID=session.executionID else {return}
  followBottom=true
  command(.retry(itemId:itemId,executionID:executionID))
 }
}
