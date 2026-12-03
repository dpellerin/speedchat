import Foundation

public enum LinkPolicy {
 public static func url(_ raw: String) -> URL? {
  guard !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
    let parts=URLComponents(string:raw), let scheme=parts.scheme?.lowercased(), ["http","https"].contains(scheme),
    let host=parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
  return parts.url
 }
}

public struct KeyModifiers: OptionSet, Sendable {
 public let rawValue: Int
 public init(rawValue:Int) {self.rawValue=rawValue}
 public static let shift=Self(rawValue:1), command=Self(rawValue:2), control=Self(rawValue:4), option=Self(rawValue:8)
}
public enum KeyboardPolicy {
 public enum Action: Equatable {
  case send,newline,newChat,stop,dismiss,pageUp,pageDown,toggleHistory,closeHistory,historyUp,historyDown,historyOpen,historyDelete,dismissLightbox,normal
 }
 public static func action(code:UInt16,modifiers:KeyModifiers,streaming:Bool=false,showingHistory:Bool=false,showingLightbox:Bool=false) -> Action {
  if code == 13 && modifiers == [.command] {return .dismiss}
  if showingLightbox {
   if code == 53 {return .dismissLightbox}
   return .normal
  }
  if code == 40 && modifiers == [.command] {return .toggleHistory}
  if showingHistory {
   if code == 53 {return .closeHistory}
   if code == 126 && modifiers.isEmpty {return .historyUp}
   if code == 125 && modifiers.isEmpty {return .historyDown}
   if (code == 36 || code == 76) && modifiers.isEmpty {return .historyOpen}
   if code == 51 && modifiers == [.command] {return .historyDelete}
   if code == 45 && (modifiers.contains(.command) || modifiers.contains(.control)) {return .newChat}
   return .normal
  }
  if code == 53 {return streaming ? .stop : .dismiss}
  if code == 45 && (modifiers.contains(.command) || modifiers.contains(.control)) {return .newChat}
  if code == 116 {return .pageUp}; if code == 121 {return .pageDown}
  if code == 36 || code == 76 {return modifiers.contains(.shift) ? .newline : .send}
  return .normal
 }
}
