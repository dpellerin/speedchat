import AppKit
import SwiftUI
import ChatCore
extension NSEvent.ModifierFlags {
 var chatModifiers:KeyModifiers {
  var result:KeyModifiers=[]
  if contains(.shift) {result.insert(.shift)};if contains(.command) {result.insert(.command)}
  if contains(.control) {result.insert(.control)};if contains(.option) {result.insert(.option)}
  return result
 }
}
@MainActor final class ComposerTextView:NSTextView {
 var send:(()->Void)?
 var onAttachImages:((PasteboardImagePayload)->Void)?
 var onDropTargetChanged:((Bool)->Void)?
 var pasteboardItemsProvider:()->[NSPasteboardItem]={NSPasteboard.general.pasteboardItems ?? []}
 var fallbackPaste:((Any?)->Void)?
 private var dropController=ImageDropTargetController()

 override func keyDown(with event:NSEvent) {
  switch KeyboardPolicy.action(code:event.keyCode,modifiers:event.modifierFlags.chatModifiers) {
  case .send:send?()
  case .newline:insertNewlineIgnoringFieldEditor(nil)
  default:super.keyDown(with:event)
  }
 }

 override func validateUserInterfaceItem(_ item:any NSValidatedUserInterfaceItem) -> Bool {
  if item.action == #selector(NSText.paste(_:)),
     isEditable,
     PasteboardImageExtractor.extractForPaste(items:pasteboardItemsProvider()) != nil {
   return true
  }
  return super.validateUserInterfaceItem(item)
 }

 override func paste(_ sender:Any?) {
  if isEditable,
     let payload=PasteboardImageExtractor.extractForPaste(items:pasteboardItemsProvider()) {
   onAttachImages?(payload)
   return
  }
  if let fallbackPaste {
   fallbackPaste(sender)
  } else {
   super.paste(sender)
  }
 }

 func handleDropEntered(items:[NSPasteboardItem]) -> NSDragOperation? {
  dropController.entered(items:items,canAccept:isEditable,onDropTargetChanged:onDropTargetChanged) ? .copy : nil
 }

 func handleDropExited() {
  dropController.exited(onDropTargetChanged:onDropTargetChanged)
 }

 func handlePerformDrop(items:[NSPasteboardItem]) -> Bool {
  dropController.perform(
   items:items,
   canAccept:isEditable,
   onDropTargetChanged:onDropTargetChanged,
   onAttachImages:onAttachImages
  )
 }

 override func draggingEntered(_ sender:any NSDraggingInfo) -> NSDragOperation {
  if let op=handleDropEntered(items:sender.draggingPasteboard.pasteboardItems ?? []) {
   return op
  }
  return super.draggingEntered(sender)
 }

 override func draggingUpdated(_ sender:any NSDraggingInfo) -> NSDragOperation {
  if let op=handleDropEntered(items:sender.draggingPasteboard.pasteboardItems ?? []) {
   return op
  }
  return super.draggingUpdated(sender)
 }

 override func draggingExited(_ sender:(any NSDraggingInfo)?) {
  if dropController.isActive {
   handleDropExited()
   return
  }
  super.draggingExited(sender)
 }

 override func prepareForDragOperation(_ sender:any NSDraggingInfo) -> Bool {
  if isEditable && PasteboardImageExtractor.canAcceptDrop(from:sender.draggingPasteboard) {
   return true
  }
  return super.prepareForDragOperation(sender)
 }

 override func performDragOperation(_ sender:any NSDraggingInfo) -> Bool {
  let items=sender.draggingPasteboard.pasteboardItems ?? []
  if isEditable && PasteboardImageExtractor.canAcceptDrop(items:items) {
   return handlePerformDrop(items:items)
  }
  return super.performDragOperation(sender)
 }

 override func concludeDragOperation(_ sender:(any NSDraggingInfo)?) {
  if dropController.isActive {
   handleDropExited()
   return
  }
  super.concludeDragOperation(sender)
 }
}
struct Composer:NSViewRepresentable {
 static let fontSize:CGFloat=15
 static let textInset=NSSize(width:10,height:15)
 static let lineFragmentPadding:CGFloat=5
 static var placeholderLeadingInset:CGFloat {textInset.width+lineFragmentPadding}
 static var placeholderTopInset:CGFloat {textInset.height}
 @Binding var text:String
 @Binding var height:CGFloat
 var enabled:Bool
 var focusToken:Int
 var send:()->Void
 var onAttachImages:((PasteboardImagePayload)->Void)?=nil
 var onDropTargetChanged:((Bool)->Void)?=nil
 func makeCoordinator() -> Coordinator {Coordinator(self)}
 func makeNSView(context:Context) -> NSScrollView {
  let scroll=NSScrollView();scroll.drawsBackground=false;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true
  let view=ComposerTextView();view.isRichText=false;view.isAutomaticQuoteSubstitutionEnabled=false;view.isAutomaticDashSubstitutionEnabled=false;view.isAutomaticTextReplacementEnabled=false
  view.font = .systemFont(ofSize:Self.fontSize);view.textColor = .labelColor;view.backgroundColor = .clear;view.drawsBackground=false
  view.textContainerInset=Self.textInset;view.isVerticallyResizable=true;view.isHorizontallyResizable=false
  view.autoresizingMask=[.width];view.textContainer?.widthTracksTextView=true;view.textContainer?.lineFragmentPadding=Self.lineFragmentPadding;view.textContainer?.containerSize=NSSize(width:400,height:CGFloat.greatestFiniteMagnitude)
  view.registerForDraggedTypes(view.registeredDraggedTypes + PasteboardImageExtractor.draggedTypes)
  view.delegate=context.coordinator;scroll.documentView=view;context.coordinator.view=view
  view.setAccessibilityLabel("Message SpeedChat");return scroll
 }
 func updateNSView(_ scroll:NSScrollView,context:Context) {
  context.coordinator.parent=self
  guard let view=scroll.documentView as? ComposerTextView else {return}
  if view.string != text {view.string=text;context.coordinator.measure()}
  view.isEditable=enabled;view.send=send
  view.onAttachImages=onAttachImages
  view.onDropTargetChanged=onDropTargetChanged
  if context.coordinator.focusToken != focusToken {
   context.coordinator.focusToken=focusToken
   DispatchQueue.main.async {
    guard enabled,let window=view.window,WindowCoordinator.canFocusComposer(isVisible:window.isVisible,isOnActiveSpace:window.isOnActiveSpace,isKey:window.isKeyWindow) else {return}
    window.makeFirstResponder(view)
   }
  }
 }
 @MainActor final class Coordinator:NSObject,NSTextViewDelegate {
  var parent:Composer
  weak var view:ComposerTextView?
  var focusToken = -1
  init(_ parent:Composer) {self.parent=parent}
  func textDidChange(_ notification:Notification) {guard let view else {return};parent.text=view.string;measure()}
  func measure() {
   guard let view,let layout=view.layoutManager,let container=view.textContainer else {return}
   layout.ensureLayout(for:container)
   let value=min(160,max(48,layout.usedRect(for:container).height+Composer.textInset.height*2))
   DispatchQueue.main.async {if abs(self.parent.height-value)>1 {self.parent.height=value}}
  }
 }
}
@MainActor final class TranscriptScroll:ObservableObject {
 weak var scroll:NSScrollView?
 var changed:((Bool)->Void)?
 var observer:NSObjectProtocol?
 var liveStartObserver:NSObjectProtocol?
 var liveEndObserver:NSObjectProtocol?
 var userScrolling=false
 var userScrolled=false
 func attach(_ view:NSView) {
  guard let found=view.enclosingScrollView, found !== scroll else {return}
  for token in [observer,liveStartObserver,liveEndObserver].compactMap({$0}) {NotificationCenter.default.removeObserver(token)}
  scroll=found;found.contentView.postsBoundsChangedNotifications=true
  observer=NotificationCenter.default.addObserver(forName:NSView.boundsDidChangeNotification,object:found.contentView,queue:.main) { [weak self] _ in
   MainActor.assumeIsolated {
    guard let self,let scroll=self.scroll,let doc=scroll.documentView else {return}
    // Geometry changes from streamed content are not evidence of user scroll intent.
    if self.userScrolling || NSApp.currentEvent?.type == .scrollWheel {
     self.userScrolled=true
     self.changed?(scroll.contentView.bounds.maxY >= doc.bounds.height-70)
    }
   }
  }
  liveStartObserver=NotificationCenter.default.addObserver(forName:NSScrollView.willStartLiveScrollNotification,object:found,queue:.main) { [weak self] _ in MainActor.assumeIsolated {self?.userScrolling=true;self?.userScrolled=true} }
  liveEndObserver=NotificationCenter.default.addObserver(forName:NSScrollView.didEndLiveScrollNotification,object:found,queue:.main) { [weak self] _ in MainActor.assumeIsolated {
   guard let self,let scroll=self.scroll,let doc=scroll.documentView else {return}
   self.changed?(scroll.contentView.bounds.maxY >= doc.bounds.height-70);self.userScrolling=false
  }}
 }
 func isNearBottom() -> Bool? {
  guard let scroll,let doc=scroll.documentView else {return nil}
  return scroll.contentView.bounds.maxY >= doc.bounds.height-70
 }
 func syncFollowBottom() {
  guard let scroll,let doc=scroll.documentView else {return}
  scroll.layoutSubtreeIfNeeded()
  changed?(scroll.contentView.bounds.maxY >= doc.bounds.height-70)
 }
 func page(_ direction:CGFloat) {
  guard let scroll,let doc=scroll.documentView else {return}
  userScrolled=true
  let clip=scroll.contentView
  let y=max(0,min(max(0,doc.bounds.height-clip.bounds.height),clip.bounds.minY+direction*clip.bounds.height*0.8))
  clip.scroll(to:NSPoint(x:0,y:y));scroll.reflectScrolledClipView(clip)
  changed?(clip.bounds.maxY >= doc.bounds.height-70)
 }
}
struct ScrollProbe:NSViewRepresentable {
 var controller:TranscriptScroll
 func makeNSView(context:Context) -> NSView {NSView()}
 func updateNSView(_ view:NSView,context:Context) {
  if view.enclosingScrollView != nil {controller.attach(view)}
  DispatchQueue.main.async {controller.attach(view)}
 }
}
