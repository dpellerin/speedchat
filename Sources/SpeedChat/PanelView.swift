import SwiftUI
import AppKit
import ChatCore

@MainActor protocol PasteboardTarget: AnyObject {
 func writeString(_ text:String) -> Bool
 func writeImage(pngData:Data?,tiffData:Data?) -> Bool
}

@MainActor final class SystemPasteboardTarget: PasteboardTarget {
 let pasteboard:NSPasteboard
 init(_ pasteboard:NSPasteboard = .general) {self.pasteboard=pasteboard}
 func writeString(_ text:String) -> Bool {
  pasteboard.clearContents()
  return pasteboard.setString(text,forType:.string)
 }
 func writeImage(pngData:Data?,tiffData:Data?) -> Bool {
  guard pngData != nil || tiffData != nil else {return false}
  pasteboard.clearContents()
  let item=NSPasteboardItem()
  if let pngData {item.setData(pngData,forType:.png)}
  if let tiffData {item.setData(tiffData,forType:.tiff)}
  return pasteboard.writeObjects([item])
 }
}

@MainActor enum NativeActions {
 static func copy(_ text:String,to target:any PasteboardTarget = SystemPasteboardTarget()) {
  _ = target.writeString(text)
 }
 @discardableResult
 static func copyImageData(_ data:Data,mediaType:String,to target:any PasteboardTarget = SystemPasteboardTarget()) -> Bool {
  guard let image=NSImage(data:data) else {return false}
  let tiff=image.tiffRepresentation
  let png:Data?
  if mediaType == "image/png" {
   png=data
  } else if let tiff,let rep=NSBitmapImageRep(data:tiff) {
   png=rep.representation(using:.png,properties:[:])
  } else {
   png=nil
  }
  return target.writeImage(pngData:png,tiffData:tiff)
 }
 @discardableResult
 static func copyMessage(
  _ message:ChatMessage,
  loadAttachmentData:(ImageAttachment)->Data?,
  to target:any PasteboardTarget = SystemPasteboardTarget()
 ) -> Bool {
  if !message.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
   return target.writeString(message.text)
  }
  guard message.role == "user",!message.attachments.isEmpty else {
   guard !message.text.isEmpty else {return false}
   return target.writeString(message.text)
  }
  for attachment in message.attachments {
   if let data=loadAttachmentData(attachment),
      copyImageData(data,mediaType:attachment.mediaType,to:target) {
    return true
   }
  }
  return false
 }
 static func open(_ url:URL) -> Bool {guard let safe=LinkPolicy.url(url.absoluteString) else {return false};return NSWorkspace.shared.open(safe)}
 static func inline(_ text:String) -> AttributedString {
  var value=(try? AttributedString(markdown:text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
  for run in value.runs {if let url=run.link,LinkPolicy.url(url.absoluteString) == nil {value[run.range].link=nil}}
  return value
 }
 static func attributedBlock(_ text:String,heading:Bool) -> NSAttributedString {
  let result=NSMutableAttributedString()
  let paragraph=NSMutableParagraphStyle()
  paragraph.lineSpacing=3
  let baseFont=heading ? NSFont.preferredFont(forTextStyle:.headline) : NSFont.systemFont(ofSize:15)
  let baseSize=baseFont.pointSize
  // SwiftUI rounds ascent and descent separately. TextKit's default rounds
  // their sum, losing a point per line and moving later link targets upward.
  paragraph.minimumLineHeight=ceil(baseFont.ascender)-floor(baseFont.descender)+ceil(baseFont.leading)
  let parsed=inline(text.isEmpty ? " " : text)
  for run in parsed.runs {
   let slice=String(parsed[run.range].characters)
   let intents=run.inlinePresentationIntent ?? []
   let font:NSFont
   if intents.contains(.code) {
    font=NSFont.monospacedSystemFont(ofSize:baseSize-1.5,weight:heading ? .semibold : .regular)
   } else if heading || intents.contains(.stronglyEmphasized) {
    let bold=heading ? baseFont : NSFont.systemFont(ofSize:baseSize,weight:.semibold)
    font=intents.contains(.emphasized) ? NSFontManager.shared.convert(bold,toHaveTrait:.italicFontMask) : bold
   } else if intents.contains(.emphasized) {
    font=NSFontManager.shared.convert(NSFont.systemFont(ofSize:baseSize),toHaveTrait:.italicFontMask)
   } else {
    font=NSFont.systemFont(ofSize:baseSize)
   }
   var attrs:[NSAttributedString.Key:Any]=[.font:font,.paragraphStyle:paragraph]
   if let url=run.link,let safe=LinkPolicy.url(url.absoluteString) {
    attrs[.link]=safe
    attrs[.cursor]=NSCursor.pointingHand
   }
   result.append(NSAttributedString(string:slice,attributes:attrs))
  }
  return result
 }
}

@MainActor final class LinkCursorView:NSView {
 let storage=NSTextStorage()
 let layoutManager=NSLayoutManager()
 let container=NSTextContainer(size:.zero)
 private var tracking:NSTrackingArea?
 private var showingHand=false
 override var isFlipped:Bool {true}
 override init(frame frameRect:NSRect) {
  super.init(frame:frameRect)
  container.lineFragmentPadding=0
  layoutManager.addTextContainer(container)
  storage.addLayoutManager(layoutManager)
 }
 required init?(coder:NSCoder) {fatalError()}
 override func hitTest(_ point:NSPoint) -> NSView? {nil}
 override func layout() {
  super.layout()
  container.containerSize=NSSize(width:max(1,bounds.width),height:CGFloat.greatestFiniteMagnitude)
  layoutManager.ensureLayout(for:container)
  window?.invalidateCursorRects(for:self)
 }
 override func resetCursorRects() {
  super.resetCursorRects()
  guard storage.length > 0 else {return}
  container.containerSize=NSSize(width:max(1,bounds.width),height:CGFloat.greatestFiniteMagnitude)
  layoutManager.ensureLayout(for:container)
  storage.enumerateAttribute(.link,in:NSRange(location:0,length:storage.length)) {value,range,_ in
   guard value != nil else {return}
   let glyphRange=layoutManager.glyphRange(forCharacterRange:range,actualCharacterRange:nil)
   let rect=layoutManager.boundingRect(forGlyphRange:glyphRange,in:container).insetBy(dx:-2,dy:-2)
   addCursorRect(rect,cursor:.pointingHand)
  }
 }
 override func updateTrackingAreas() {
  super.updateTrackingAreas()
  if let tracking {removeTrackingArea(tracking)}
  let area=NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.cursorUpdate,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
  addTrackingArea(area)
  tracking=area
 }
 func linkURL(at point:NSPoint) -> URL? {
  guard storage.length > 0 else {return nil}
  container.containerSize=NSSize(width:max(1,bounds.width),height:CGFloat.greatestFiniteMagnitude)
  layoutManager.ensureLayout(for:container)
  var fraction:CGFloat=0
  let glyphIndex=layoutManager.glyphIndex(for:point,in:container,fractionOfDistanceThroughGlyph:&fraction)
  guard glyphIndex < layoutManager.numberOfGlyphs else {return nil}
  let lineRect=layoutManager.lineFragmentUsedRect(forGlyphAt:glyphIndex,effectiveRange:nil)
  let glyphRect=layoutManager.boundingRect(forGlyphRange:NSRange(location:glyphIndex,length:1),in:container)
  let hitRect=glyphRect.insetBy(dx:-4,dy:-3).union(NSRect(x:glyphRect.minX-2,y:lineRect.minY,width:max(8,glyphRect.width+4),height:lineRect.height))
  guard hitRect.contains(point) else {return nil}
  let charIndex=layoutManager.characterIndexForGlyph(at:glyphIndex)
  guard charIndex < storage.length else {return nil}
  return storage.attribute(.link,at:charIndex,effectiveRange:nil) as? URL
 }
 private func updateCursor(with event:NSEvent) {
  let point=convert(event.locationInWindow,from:nil)
  if bounds.contains(point) && linkURL(at:point) != nil {
   showingHand=true
   NSCursor.pointingHand.set()
   DispatchQueue.main.async { [weak self] in
    if self?.showingHand == true {NSCursor.pointingHand.set()}
   }
  } else if showingHand {
   showingHand=false
   NSCursor.arrow.set()
  }
 }
 override func mouseMoved(with event:NSEvent) {updateCursor(with:event)}
 override func cursorUpdate(with event:NSEvent) {updateCursor(with:event)}
 override func mouseExited(with event:NSEvent) {
  if showingHand {showingHand=false;NSCursor.arrow.set()}
 }
}

struct LinkCursorProbe:NSViewRepresentable {
 let text:String
 let heading:Bool
 func makeNSView(context:Context) -> LinkCursorView {
  let view=LinkCursorView()
  view.storage.setAttributedString(NativeActions.attributedBlock(text,heading:heading))
  return view
 }
 func updateNSView(_ view:LinkCursorView,context:Context) {
  view.storage.setAttributedString(NativeActions.attributedBlock(text,heading:heading))
  view.needsLayout=true
 }
}

struct ProseView:View {
 let text:String
 var body:some View {
  VStack(alignment:.leading,spacing:5) {
   ForEach(Array(ProseBlocks.parse(text).enumerated()),id:\.offset) { _,block in
    if block.heading {
     Text(NativeActions.inline(block.text)).font(.headline).textSelection(.enabled)
      .overlay(LinkCursorProbe(text:block.text,heading:true)).padding(.top,5)
    } else {
     Text(NativeActions.inline(block.text.isEmpty ? " " : block.text)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
      .overlay(LinkCursorProbe(text:block.text,heading:false))
    }
   }
  }.font(.system(size:15)).lineSpacing(3)
 }
}
struct MessageAttachmentStrip:View {
 let attachments:[ImageAttachment]
 let loadAttachmentData:(ImageAttachment)->Data?
 var onSelectAttachment:((ImageAttachment)->Void)?
 var onUnavailable:((String)->Void)?
 var body:some View {
  ScrollView(.horizontal,showsIndicators:false) {
   HStack(spacing:8) {
    ForEach(attachments) {attachment in
     if let data=loadAttachmentData(attachment),let image=NSImage(data:data) {
      Button {onSelectAttachment?(attachment)} label:{
       Image(nsImage:image)
        .resizable()
        .scaledToFill()
        .frame(width:88,height:88)
        .clipShape(RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(Color.secondary.opacity(0.22),lineWidth:1))
      }
      .buttonStyle(.plain)
      .help("Preview image")
      .accessibilityLabel("Preview attached image")
      .accessibilityIdentifier("speedchat-message-attachment-\(attachment.id)")
     } else {
      VStack(spacing:4) {
       Image(systemName:"photo")
        .font(.system(size:18))
        .foregroundStyle(.secondary)
       Text("Image unavailable")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      }
      .padding(6)
      .frame(width:88,height:88)
      .background {RoundedRectangle(cornerRadius:10).fill(Color.secondary.opacity(0.1))}
      .overlay(RoundedRectangle(cornerRadius:10).stroke(Color.secondary.opacity(0.25),lineWidth:1))
      .accessibilityIdentifier("speedchat-message-attachment-unavailable-\(attachment.id)")
      .onAppear {onUnavailable?(attachment.id)}
     }
    }
   }
  }
 }
}

struct MessageView:View {
 let message:ChatMessage
 var loadAttachmentData:(ImageAttachment)->Data?={_ in nil}
 var onSelectAttachment:((ImageAttachment)->Void)?
 var onUnavailableAttachment:((String)->Void)?
 private var isImageOnlyUserMessage:Bool {
  message.role == "user" && message.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !message.attachments.isEmpty
 }
 var body:some View {
  VStack(alignment:.leading,spacing:10) {
   HStack {
    Text(message.role == "user" ? "You" : "SpeedChat").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
    Spacer()
    Button {_ = NativeActions.copyMessage(message,loadAttachmentData:loadAttachmentData)} label:{Image(systemName:"doc.on.doc")}
     .buttonStyle(.plain)
     .help(isImageOnlyUserMessage ? "Copy image" : "Copy message")
     .accessibilityLabel("Copy message")
   }
   if message.role == "user" {
    if !message.attachments.isEmpty {
     MessageAttachmentStrip(attachments:message.attachments,loadAttachmentData:loadAttachmentData,onSelectAttachment:onSelectAttachment,onUnavailable:onUnavailableAttachment)
    }
    if !message.text.isEmpty {
     Text(message.text).font(.system(size:15)).textSelection(.enabled)
    }
   }
   else {ForEach(MarkdownBlocks.parse(message.text)) {part in
    if part.code {
     VStack(alignment:.leading,spacing:9) {
      HStack {Text(part.language.isEmpty ? "CODE" : part.language.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.secondary);Spacer();Button {NativeActions.copy(part.text)} label:{Label("Copy",systemImage:"doc.on.doc")}.buttonStyle(.borderless).help("Copy code")}
      Divider()
      ScrollView(.horizontal) {Text(part.text).font(.system(size:13,design:.monospaced)).textSelection(.enabled).fixedSize(horizontal:true,vertical:false).frame(maxWidth:.infinity,alignment:part.language == "math" ? .center : .leading)}
     }.padding(12).background {RoundedRectangle(cornerRadius:10).fill(Color.secondary.opacity(0.1))}
    } else {ProseView(text:part.text)}
   }}
  }.frame(maxWidth:.infinity,alignment:.leading).padding(14).background {RoundedRectangle(cornerRadius:14).fill(message.role == "user" ? Color.accentColor.opacity(0.08) : Color.clear)}
 }
}
struct PanelView:View {
 @ObservedObject var store:ChatStore
 @ObservedObject var preferences:Preferences
 @ObservedObject var scroll:TranscriptScroll
 var settings:()->Void
 var dismiss:()->Void
 @Environment(\.colorScheme) private var colorScheme
 // Use the property wrapper, not the newer SDK's same-named State macro.
 private typealias ViewState<Value> = SwiftUI.State<Value>
 @ViewState private var showingErrorDetails=false
 var body:some View {
  ZStack {
   VStack(spacing:0) {
    header
    Divider()
    if store.showingHistory {
     historySearchBar
     Divider()
     historyList
     Divider()
     historyFooter
    } else {
     transcript
     Divider()
     footer
    }
   }
   if let lightbox=store.lightboxImage {
    ImageLightboxOverlay(image:lightbox,dismiss:{store.dismissLightbox()})
   }
  }
   .frame(minWidth:400,minHeight:460)
   .background(colorScheme == .light ? Color.white : Color(nsColor:.windowBackgroundColor))
   .overlay {
    if store.isDropTargeted && !store.showingHistory {
     ZStack {
      RoundedRectangle(cornerRadius:12)
       .fill(Color.accentColor.opacity(0.05))
       .overlay(
        RoundedRectangle(cornerRadius:12)
         .strokeBorder(Color.accentColor.opacity(0.55),style:StrokeStyle(lineWidth:2,dash:[6,4]))
       )
       .padding(8)
      Label("Drop images to attach",systemImage:"photo.badge.plus")
       .font(.callout.weight(.medium))
       .foregroundStyle(Color.accentColor)
       .padding(.horizontal,14)
       .padding(.vertical,8)
       .background(.regularMaterial,in:Capsule())
       .overlay(Capsule().stroke(Color.accentColor.opacity(0.35),lineWidth:1))
     }
     .allowsHitTesting(false)
     .accessibilityIdentifier("speedchat-drop-target-overlay")
    }
   }
   .environment(\.openURL,OpenURLAction {url in NativeActions.open(url) ? .handled : .discarded})
   .onAppear {scroll.changed={near in store.followBottom=near}}
   .alert(
    "Delete conversation?",
    isPresented:Binding(
     get:{store.pendingDeleteEntry != nil},
     set:{if !$0 {store.cancelDeleteHistoryConversation()}}
    ),
    presenting:store.pendingDeleteEntry
   ) { _ in
    Button("Delete",role:.destructive) {
     store.confirmDeleteHistoryConversation()
    }
    Button("Cancel",role:.cancel) {
     store.cancelDeleteHistoryConversation()
    }
   } message: {entry in
    Text(Self.deleteConversationMessage(for:entry.title))
   }
 }
 static func deleteConversationMessage(for title:String)->String {
  "“\(title)” will be permanently deleted from SpeedChat."
 }
 private var header:some View {
  HStack(spacing:12) {
   if store.showingHistory {
    Button {store.closeHistory()} label:{Label("Back",systemImage:"chevron.left").font(.callout)}
     .buttonStyle(.borderless)
     .help("Return to current conversation (Esc)")
     .accessibilityIdentifier("speedchat-history-back")
    DragHeader().frame(height:24).frame(minWidth:50,maxWidth:.infinity)
    Button {store.newChat()} label:{Label("New Chat",systemImage:"square.and.pencil").font(.callout)}
     .buttonStyle(.borderless)
     .disabled(!store.session.canInteract)
     .help("Start a new conversation (⌘N)")
     .accessibilityIdentifier("speedchat-history-new-chat")
   } else {
    Button {store.openHistory()} label:{Label("History",systemImage:"clock.arrow.circlepath").font(.callout)}
     .buttonStyle(.borderless)
     .disabled(!store.session.canOpenHistory)
     .help("Conversation History (⌘K)")
     .accessibilityLabel("Conversation History")
     .accessibilityIdentifier("speedchat-history-button")
    DragHeader().frame(height:24).frame(minWidth:50,maxWidth:.infinity)
    Menu {
     if store.session.models.isEmpty {
      Button("Configure OpenRouter in Settings…") {settings()}
     } else {
      ForEach(store.session.models) {model in
       Button {store.selectModel(model.model)} label:{if model.model == store.session.selectedModel {Label(model.displayName,systemImage:"checkmark")} else {Text(model.displayName)}}
      }
      Divider()
      Button("OpenRouter Settings…") {settings()}
     }
    } label:{Label(modelLabel,systemImage:"sparkle").font(.callout)}.disabled(!store.session.canInteract || store.session.models.isEmpty).help("Select the model for your next message")
   }
  }.padding(.horizontal,18).padding(.vertical,8)
 }
 private var historySearchBar:some View {
  HStack(spacing:8) {
   Image(systemName:"magnifyingglass")
    .font(.system(size:13))
    .foregroundStyle(.secondary)
   HistorySearchField(
    text:Binding(
     get:{store.historyQuery},
     set:{store.updateHistoryQuery($0)}
    ),
    focusToken:store.historyFocusToken,
    onClear:{store.clearHistoryQuery()},
    onEscape:{store.closeHistory()},
    onMoveUp:{store.moveHistorySelection(-1)},
    onMoveDown:{store.moveHistorySelection(1)},
    onSubmit:{store.openSelectedHistoryConversation()}
   )
   .frame(height:22)
  }
  .padding(.horizontal,12)
  .padding(.vertical,8)
  .background {
   RoundedRectangle(cornerRadius:10)
    .fill(Color(nsColor:.textBackgroundColor).opacity(0.75))
  }
  .overlay {
   RoundedRectangle(cornerRadius:10)
    .stroke(Color.secondary.opacity(0.2),lineWidth:1)
  }
  .padding(.horizontal,14)
  .padding(.vertical,10)
 }
 private var historyList:some View {
  Group {
   if store.historyEntries.isEmpty {
    let emptyTitle=store.hasActiveHistoryQuery ? "No matching conversations" : "No saved conversations yet"
    VStack(spacing:12) {
     if store.hasActiveHistoryQuery {
      Image(systemName:"magnifyingglass").font(.system(size:30)).foregroundStyle(.secondary)
      Text(emptyTitle).font(.title3.weight(.medium)).textSelection(.enabled)
       .accessibilityLabel(emptyTitle)
       .accessibilityIdentifier("speedchat-history-no-matches")
      Text("Try different words or clear the search.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
     } else {
      Image(systemName:"clock.arrow.circlepath").font(.system(size:30)).foregroundStyle(.secondary)
      Text(emptyTitle).font(.title3.weight(.medium)).textSelection(.enabled)
       .accessibilityLabel(emptyTitle)
       .accessibilityIdentifier("speedchat-history-empty")
      Text("Conversations with at least one message appear here.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
     }
    }
    .frame(maxWidth:.infinity,maxHeight:.infinity).padding(24)
    .onChange(of:emptyTitle,initial:true) {_,title in
     if store.fixtureMode {store.fixtureHistoryEmptyTitle=title}
    }
    .onDisappear {
     if store.fixtureMode {store.fixtureHistoryEmptyTitle=""}
    }
   } else {
    ScrollViewReader {proxy in
     ScrollView {
      LazyVStack(alignment:.leading,spacing:6) {
       ForEach(Array(store.historyEntries.enumerated()),id:\.element.id) {index,entry in
        HistoryRowView(
         entry:entry,
         isCurrent:entry.id == store.session.conversationId,
         isSelected:index == store.selectedHistoryIndex,
         open:{
          store.openHistoryConversation(
           id:entry.id,
           scrollToMessageId:store.hasActiveHistoryQuery ? entry.firstMatchingMessageId : nil
          )
         },
         delete:{
          store.requestDeleteHistoryConversation(entry)
         }
        ).id(entry.id)
       }
      }.padding(14)
     }
     .onChange(of:store.selectedHistoryIndex) {_,index in
      guard store.historyEntries.indices.contains(index) else {return}
      proxy.scrollTo(store.historyEntries[index].id,anchor:nil)
     }
    }
   }
  }.frame(maxWidth:.infinity,maxHeight:.infinity)
 }
 private var historyFooter:some View {
  HStack {
   Text("↑↓ Navigate   ↵ Open   ⌘⌫ Delete   ⌘N New   Esc Back").font(.system(size:10)).foregroundStyle(.secondary)
   Spacer(minLength:0)
  }.padding(.horizontal,18).padding(.vertical,10)
 }
 private var transcript:some View {
  // Rebuild the scroll container when loading a conversation so its lazy
  // layout and clip position cannot carry over from the previous transcript.
  ScrollViewReader {proxy in
   ZStack(alignment:.bottomTrailing) {
    ScrollView {
     LazyVStack(alignment:.leading,spacing:18) {
      if store.session.messages.isEmpty {emptyState}
      ForEach(store.session.messages) {message in MessageView(message:message,loadAttachmentData:{store.loadAttachmentData(for:$0)},onSelectAttachment:{_ = store.openLightbox(attachment:$0)},onUnavailableAttachment:{id in if store.fixtureMode {store.fixtureUnavailableAttachmentIds.insert(id)}}).id(message.id)}
      Color.clear.frame(height:1).id("bottom")
     }.padding(20).background(ScrollProbe(controller:scroll))
    }.onChange(of:store.session.messages) {old,messages in
     guard let last=messages.last else {return}
     if old.last?.id != last.id {
      scroll.userScrolled=false
      store.followBottom=true
     }
     guard store.followBottom && !scroll.userScrolled else {return}
     proxy.scrollTo(last.id,anchor:.top)
    }
    .task(id:store.session.transcriptID) {
     guard !store.session.messages.isEmpty else {
      store.clearScrollTarget()
      scroll.userScrolled=false
      store.followBottom=true
      return
     }
     if let targetId=store.consumeScrollTarget(),
        store.session.messages.contains(where:{$0.id == targetId}) {
      scroll.userScrolled=true
      proxy.scrollTo(targetId,anchor:.center)
      await Task.yield()
      proxy.scrollTo(targetId,anchor:.center)
      try? await Task.sleep(for:.milliseconds(30))
      proxy.scrollTo(targetId,anchor:.center)
      scroll.syncFollowBottom()
     } else {
      scroll.userScrolled=false
      store.followBottom=true
      proxy.scrollTo("bottom",anchor:.bottom)
      await Task.yield()
      proxy.scrollTo("bottom",anchor:.bottom)
     }
    }
    if !store.followBottom {Button {store.clearScrollTarget();scroll.userScrolled=false;store.followBottom=true;proxy.scrollTo("bottom",anchor:.bottom)} label:{Label("Latest",systemImage:"arrow.down")}.buttonStyle(.borderedProminent).padding(14).accessibilityIdentifier("speedchat-latest-button")}
   }
  }.id(store.session.transcriptID)
 }
 private var emptyState:some View {
  Group {
   if store.session.phase == .unconfigured {
    VStack(spacing:14) {
     Image(systemName:"key.fill").font(.system(size:30)).foregroundStyle(Color.accentColor)
     Text("Add an OpenRouter API key").font(.title2.weight(.medium))
     Text("Open Settings to add your OpenRouter API key and start chatting.\nSaved conversations remain available in History.")
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
     OpenSettingsButton(action:settings)
      .fixedSize()
      .padding(.top,4)
    }
   } else {
    VStack(spacing:14) {
     Image(systemName:"sparkles").font(.system(size:32)).foregroundStyle(Color.accentColor)
     Text("What’s on your mind?").font(.title2.weight(.medium))
     Text("A quiet space to ask, explore, and think.\nYour conversation resumes when you return.")
      .foregroundStyle(.secondary)
      .multilineTextAlignment(.center)
    }
   }
  }.frame(maxWidth:.infinity).padding(.top,80).padding(.bottom,40)
 }
 private var footer:some View {VStack(alignment:.leading,spacing:10) {status;composer;hints}.padding(18)}
 private var status:some View {
  HStack(spacing:7) {
   if store.session.busy || store.session.phase == .connecting {ProgressView().controlSize(.small)}
   Circle().fill(store.session.failed ? Color.red : (store.session.canInteract ? Color.green : Color.secondary)).frame(width:6,height:6)
   Text(store.session.notice).font(.caption).foregroundStyle(store.session.failed ? Color.red : Color.secondary).lineLimit(2).textSelection(.enabled)
    .accessibilityLabel(Text(store.session.notice))
    .accessibilityIdentifier("speedchat-status")
    .onChange(of:store.session.notice,initial:true) {_,notice in
     if store.fixtureMode {store.fixtureStatusNotice=notice}
    }
   Spacer(minLength:0)
   if store.session.failed {
    Button("Details") {showingErrorDetails=true}.controlSize(.small).accessibilityLabel("Show error details")
     .popover(isPresented:$showingErrorDetails,arrowEdge:.top) {
      VStack(alignment:.leading,spacing:12) {
       HStack {
        Text("Request failed").font(.headline)
        Spacer()
        Button {NativeActions.copy(store.session.errorDetails)} label:{Label("Copy",systemImage:"doc.on.doc")}.help("Copy full error").accessibilityLabel("Copy full error")
       }
       ScrollView {
        Text(store.session.errorDetails).font(.callout).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
       }.frame(height:220)
      }.padding(16).frame(width:380)
     }
     .onChange(of:store.session.notice) {showingErrorDetails=false}
   }
   if store.session.canRetry {Button("Retry",action:store.retry).controlSize(.small)}
  }
 }
 private var draftAttachmentStrip:some View {
  ScrollView(.horizontal,showsIndicators:false) {
   HStack(spacing:8) {
    ForEach(store.draftAttachments) {attachment in
     ZStack(alignment:.topTrailing) {
      if let image=NSImage(data:attachment.data) {
       Button {store.openLightbox(draftAttachment:attachment)} label:{
        Image(nsImage:image)
         .resizable()
         .scaledToFill()
         .frame(width:56,height:56)
         .clipShape(RoundedRectangle(cornerRadius:8))
         .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.secondary.opacity(0.25),lineWidth:1))
       }
       .buttonStyle(.plain)
       .help("Preview image")
       .accessibilityLabel("Preview attached image")
       .accessibilityIdentifier("speedchat-draft-attachment-\(attachment.id)")
      } else {
       RoundedRectangle(cornerRadius:8)
        .fill(Color.secondary.opacity(0.12))
        .frame(width:56,height:56)
      }
      Button {store.removeDraftAttachment(id:attachment.id)} label:{
       Image(systemName:"xmark.circle.fill")
        .font(.system(size:15))
        .symbolRenderingMode(.palette)
        .foregroundStyle(Color.white,Color.black.opacity(0.75))
      }
      .buttonStyle(.plain)
      .offset(x:4,y:-4)
      .help("Remove image")
      .accessibilityLabel("Remove image")
      .accessibilityIdentifier("speedchat-draft-attachment-remove-\(attachment.id)")
     }
     .padding(.top,4)
     .padding(.trailing,4)
    }
   }
   .padding(.horizontal,12)
   .padding(.top,8)
   .padding(.bottom,4)
  }
 }
 private var composer:some View {
  VStack(alignment:.leading,spacing:0) {
   if !store.draftAttachments.isEmpty {
    draftAttachmentStrip
    Divider().opacity(0.4)
   }
   if let notice=store.attachmentNotice {
    HStack(spacing:6) {
     Image(systemName:"info.circle").font(.caption).foregroundStyle(.secondary)
     Text(notice)
      .font(.caption)
      .foregroundStyle(.secondary)
      .lineLimit(2)
      .accessibilityIdentifier("speedchat-attachment-notice")
     Spacer(minLength:0)
     Button {store.dismissAttachmentNotice()} label:{
      Image(systemName:"xmark").font(.caption2)
     }
     .buttonStyle(.plain)
     .foregroundStyle(.secondary)
     .help("Dismiss notice")
     .accessibilityLabel("Dismiss attachment notice")
    }
    .padding(.horizontal,12)
    .padding(.vertical,6)
    Divider().opacity(0.4)
   }
   HStack(alignment:.bottom,spacing:6) {
    AttachImagesButton(
     enabled:store.session.canSend && store.draftAttachments.count < ImageAttachmentLimits.maxAttachmentsPerMessage,
     action:{store.attachImagesFromFilePicker()}
    )
    .frame(width:28,height:28)
    .padding(.leading,8)
    .padding(.bottom,9)
    ZStack(alignment:.topLeading) {
     if store.draft.isEmpty {Text(store.session.streaming ? "Press Esc to stop" : (store.session.phase == .unconfigured ? "Add an OpenRouter API key in Settings" : (store.draftAttachments.isEmpty ? "Message SpeedChat" : "Add a caption or press Return to send"))).font(.system(size:Composer.fontSize)).foregroundStyle(.tertiary).padding(.leading,Composer.placeholderLeadingInset).padding(.top,Composer.placeholderTopInset).allowsHitTesting(false)}
     Composer(
      text:$store.draft,
      height:$store.composerHeight,
      enabled:true,
      focusToken:store.focusToken,
      send:store.send,
      onAttachImages:{store.attachPasteboardPayload($0)},
      onDropTargetChanged:{store.setDropTargeted($0,source:.composer)}
     ).frame(height:store.composerHeight)
    }
    Button {if store.session.streaming {store.interrupt()} else {store.send()}} label:{Image(systemName:store.session.streaming ? "stop.fill" : "arrow.up").font(.system(size:15,weight:.semibold)).frame(width:30,height:30)}.buttonStyle(.borderedProminent).clipShape(Circle()).disabled(!store.session.streaming && !store.canSendDraft).help(store.session.streaming ? "Stop response" : "Send message").padding(8)
   }
  }.background {RoundedRectangle(cornerRadius:16).fill(Color(nsColor:.textBackgroundColor).opacity(0.75))}.overlay(RoundedRectangle(cornerRadius:16).stroke(store.isDropTargeted ? Color.accentColor.opacity(0.65) : Color.secondary.opacity(0.2),lineWidth:store.isDropTargeted ? 1.5 : 1))
 }
 private var hints:some View {
  VStack(alignment:.leading,spacing:4) {
   Text("↵ Send   ⇧↵ Newline   ⌘K History   ⌘N New   Esc Hide / Stop")
   if preferences.metrics {Text("Ready \(Int(store.readyMs)) ms · First \(Int(store.session.metrics["first-token"] ?? 0)) ms · Total \(Int(store.session.metrics["response"] ?? 0)) ms").help("Cold starts: \(store.coldStarts), warm reopens: \(store.warmReopens)")}
  }.font(.system(size:10)).foregroundStyle(.secondary)
 }
 static func headerModelLabel(for session:ChatSession)->String {
  let selected=session.selectedModel
  let label=session.models.first(where:{$0.model == selected})?.displayName ?? selected
  return label.isEmpty ? "Model" : label
 }
 private var modelLabel:String {
  Self.headerModelLabel(for:store.session)
 }
}
struct DragHeader:NSViewRepresentable {
 func makeNSView(context:Context)->HeaderDragView {HeaderDragView()}
 func updateNSView(_ view:HeaderDragView,context:Context) {}
}
@MainActor final class HeaderDragView:NSView {
 override func mouseDown(with event:NSEvent) {window?.performDrag(with:event)}
}

@MainActor private enum HistoryTimeFormatter {
 private static let formatter:RelativeDateTimeFormatter={
  let value=RelativeDateTimeFormatter()
  value.unitsStyle = .abbreviated
  return value
 }()
 static func relativeString(for isoTimestamp:String,now:Date=Date()) -> String {
  guard let date=StateStore.parseTimestamp(isoTimestamp) else {return ""}
  if abs(now.timeIntervalSince(date)) < 45 {return "Just now"}
  return formatter.localizedString(for:date,relativeTo:now)
 }
}

private struct HistoryRowView:View {
 let entry:HistoryEntry
 let isCurrent:Bool
 let isSelected:Bool
 let open:()->Void
 let delete:()->Void
 private typealias ViewState<Value> = SwiftUI.State<Value>
 @ViewState private var hovered=false
 var body:some View {
  HStack(alignment:.center,spacing:8) {
   Button(action:open) {
    VStack(alignment:.leading,spacing:4) {
     HStack(spacing:8) {
      Text(Self.highlighted(entry.title,ranges:entry.titleMatchRanges,fontSize:14,highlightWeight:.bold))
       .font(.system(size:14,weight:.semibold))
       .foregroundStyle(.primary)
       .lineLimit(1)
      if isCurrent {
       Text("Current")
        .font(.caption2.weight(.medium))
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal,6)
        .padding(.vertical,2)
        .background(Capsule().fill(Color.accentColor.opacity(0.14)))
      }
      Spacer(minLength:8)
      Text(HistoryTimeFormatter.relativeString(for:entry.updatedAt))
       .font(.caption)
       .foregroundStyle(.secondary)
       .lineLimit(1)
     }
     if !entry.preview.isEmpty {
      Text(Self.highlighted(entry.preview,ranges:entry.previewMatchRanges,fontSize:13,highlightWeight:.semibold))
       .font(.system(size:13))
       .foregroundStyle(.secondary)
       .lineLimit(2)
       .multilineTextAlignment(.leading)
     }
    }
    .frame(maxWidth:.infinity,alignment:.leading)
    .contentShape(Rectangle())
   }
   .buttonStyle(.plain)
   .accessibilityIdentifier("history-row-\(entry.id)")

   if hovered || isSelected {
    HistoryRowDeleteButton(
     conversationId:entry.id,
     title:entry.title,
     action:delete
    )
    .frame(width:24,height:24)
   }
  }
  .padding(.horizontal,12)
  .padding(.vertical,10)
  .background {
   RoundedRectangle(cornerRadius:10)
    .fill(isSelected ? Color.accentColor.opacity(0.14) : (hovered ? Color.secondary.opacity(0.08) : Color.clear))
  }
  .overlay {
   RoundedRectangle(cornerRadius:10)
    .stroke(isSelected ? Color.accentColor.opacity(0.35) : Color.clear,lineWidth:1)
  }
  .contentShape(RoundedRectangle(cornerRadius:10))
  .onHover {hovered=$0}
 }

 private static func highlighted(
  _ text:String,
  ranges:[HistoryMatchRange],
  fontSize:CGFloat,
  highlightWeight:Font.Weight
 ) -> AttributedString {
  var attributed=AttributedString(text)
  guard !ranges.isEmpty else {return attributed}
  let totalCount=text.count
  for range in ranges {
   guard range.start >= 0,range.end > range.start,range.end <= totalCount else {continue}
   let lower=text.index(text.startIndex,offsetBy:range.start)
   let upper=text.index(text.startIndex,offsetBy:range.end)
   guard let attrLower=AttributedString.Index(lower,within:attributed),
         let attrUpper=AttributedString.Index(upper,within:attributed) else {continue}
   attributed[attrLower..<attrUpper].foregroundColor = .primary
   attributed[attrLower..<attrUpper].backgroundColor = Color.accentColor.opacity(0.22)
   attributed[attrLower..<attrUpper].font = .system(size:fontSize,weight:highlightWeight)
  }
  return attributed
 }
}

@MainActor final class HistoryDeleteNSButton:NSButton {
 var onDelete:(()->Void)?
 private var tracking:NSTrackingArea?
 private var isHovered=false {
  didSet {
   contentTintColor=isHovered ? .systemRed : .secondaryLabelColor
   layer?.backgroundColor=isHovered ? NSColor.systemRed.withAlphaComponent(0.12).cgColor : NSColor.clear.cgColor
  }
 }
 override init(frame frameRect:NSRect) {
  super.init(frame:frameRect)
  isBordered=false
  bezelStyle = .inline
  wantsLayer=true
  layer?.cornerRadius=6
  image=NSImage(systemSymbolName:"trash",accessibilityDescription:"Delete conversation")
  symbolConfiguration=NSImage.SymbolConfiguration(pointSize:12,weight:.regular)
  contentTintColor = .secondaryLabelColor
  imageScaling = .scaleNone
  toolTip="Delete conversation (⌘⌫)"
  refusesFirstResponder=true
  target=self
  action=#selector(pressed)
 }
 required init?(coder:NSCoder) {fatalError()}
 override func updateTrackingAreas() {
  super.updateTrackingAreas()
  if let tracking {removeTrackingArea(tracking)}
  let area=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeAlways,.inVisibleRect],owner:self,userInfo:nil)
  addTrackingArea(area)
  tracking=area
 }
 override func mouseEntered(with event:NSEvent) {isHovered=true}
 override func mouseExited(with event:NSEvent) {isHovered=false}
 @objc private func pressed() {onDelete?()}
}

private struct HistoryRowDeleteButton:NSViewRepresentable {
 let conversationId:String
 let title:String
 let action:()->Void
 func makeNSView(context:Context)->HistoryDeleteNSButton {
  let button=HistoryDeleteNSButton()
  update(button)
  return button
 }
 func updateNSView(_ button:HistoryDeleteNSButton,context:Context) {
  update(button)
 }
 private func update(_ button:HistoryDeleteNSButton) {
  button.onDelete=action
  button.setAccessibilityLabel("Delete \(title)")
  button.setAccessibilityIdentifier("history-delete-\(conversationId)")
 }
}

@MainActor final class OpenSettingsNSButton:NSButton {
 var onOpenSettings:(()->Void)?
 override init(frame frameRect:NSRect) {
  super.init(frame:frameRect)
  title="Open Settings…"
  bezelStyle = .rounded
  bezelColor = .controlAccentColor
  controlSize = .large
  target=self
  action=#selector(pressed)
  setAccessibilityLabel("Open Settings…")
  setAccessibilityIdentifier("speedchat-open-settings-button")
 }
 required init?(coder:NSCoder) {fatalError()}
 @objc private func pressed() {onOpenSettings?()}
}

private struct OpenSettingsButton:NSViewRepresentable {
 let action:()->Void
 func makeNSView(context:Context)->OpenSettingsNSButton {
  let button=OpenSettingsNSButton()
  button.onOpenSettings=action
  return button
 }
 func updateNSView(_ button:OpenSettingsNSButton,context:Context) {
  button.onOpenSettings=action
 }
}

@MainActor final class AttachImagesNSButton:NSButton {
 var onAttach:(()->Void)?
 override init(frame frameRect:NSRect) {
  super.init(frame:frameRect)
  isBordered=false
  bezelStyle = .inline
  wantsLayer=true
  layer?.cornerRadius=6
  image=NSImage(systemSymbolName:"paperclip",accessibilityDescription:"Attach images")
  symbolConfiguration=NSImage.SymbolConfiguration(pointSize:14,weight:.medium)
  contentTintColor = .secondaryLabelColor
  imageScaling = .scaleNone
  toolTip="Attach images"
  refusesFirstResponder=true
  target=self
  action=#selector(pressed)
  setAccessibilityLabel("Attach images")
  setAccessibilityIdentifier("speedchat-attach-button")
 }
 required init?(coder:NSCoder) {fatalError()}
 @objc private func pressed() {onAttach?()}
}

private struct AttachImagesButton:NSViewRepresentable {
 let enabled:Bool
 let action:()->Void
 func makeNSView(context:Context)->AttachImagesNSButton {
  let button=AttachImagesNSButton()
  button.onAttach=action
  button.isEnabled=enabled
  return button
 }
 func updateNSView(_ button:AttachImagesNSButton,context:Context) {
  button.onAttach=action
  button.isEnabled=enabled
 }
}

@MainActor final class LightboxBackdropNSView:NSView {
 var attachmentId:String=""
 var onDismiss:(()->Void)?
 override func mouseDown(with event:NSEvent) {
  onDismiss?()
 }
}

private struct LightboxBackdrop:NSViewRepresentable {
 let attachmentId:String
 let onDismiss:()->Void
 func makeNSView(context:Context)->LightboxBackdropNSView {
  let view=LightboxBackdropNSView()
  view.attachmentId=attachmentId
  view.onDismiss=onDismiss
  view.setAccessibilityLabel("Dismiss image preview")
  view.setAccessibilityIdentifier("speedchat-lightbox-backdrop")
  return view
 }
 func updateNSView(_ view:LightboxBackdropNSView,context:Context) {
  view.attachmentId=attachmentId
  view.onDismiss=onDismiss
 }
}

private struct ImageLightboxOverlay:View {
 let image:LightboxImage
 let dismiss:()->Void
 var body:some View {
  ZStack {
   Color.black.opacity(0.78)
    .ignoresSafeArea()
    .overlay(LightboxBackdrop(attachmentId:image.id,onDismiss:dismiss))
   VStack(spacing:12) {
    HStack {
     Spacer()
     Button(action:dismiss) {
      Image(systemName:"xmark.circle.fill")
       .font(.system(size:22))
       .symbolRenderingMode(.palette)
       .foregroundStyle(Color.white,Color.black.opacity(0.55))
     }
     .buttonStyle(.plain)
     .help("Close preview (Esc)")
     .accessibilityLabel("Close image preview")
     .accessibilityIdentifier("speedchat-lightbox-close")
    }
    Spacer(minLength:0)
    if let nsImage=NSImage(data:image.data) {
     Image(nsImage:nsImage)
      .resizable()
      .scaledToFit()
      .clipShape(RoundedRectangle(cornerRadius:10))
      .shadow(color:.black.opacity(0.45),radius:24,y:8)
      .onTapGesture {}
      .accessibilityLabel("Full-size image preview")
      .accessibilityIdentifier("speedchat-lightbox-image-\(image.id)")
    }
    Spacer(minLength:0)
    Text("Esc or click outside to close")
     .font(.caption)
     .foregroundStyle(Color.white.opacity(0.75))
   }
   .padding(24)
  }
  .frame(maxWidth:.infinity,maxHeight:.infinity)
  .accessibilityIdentifier("speedchat-lightbox-overlay")
 }
}
