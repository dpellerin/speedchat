import Testing
import Foundation
import ChatCore
@testable import SpeedChat

@Test @MainActor func nativeBridgeStartsUnconfiguredWithoutApiKeyAndTransitionsToReadyOnReload() async throws {
 let root = FileManager.default.temporaryDirectory.appendingPathComponent("mac-native-bridge-" + UUID().uuidString)
 try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
 defer { try? FileManager.default.removeItem(at: root) }

 let stateDir = root.appendingPathComponent("state")
 let configURL = stateDir.appendingPathComponent("openrouter.json")
 let stateURL = stateDir.appendingPathComponent("state.json")
 let options = ChatClientOptions(
  openRouterConfigURL: configURL,
  stateURL: stateURL,
  env: ["SPEEDCHAT_STATE_DIR": stateDir.path]
 )

 let bridge = BridgeProcess()
 let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
 let timeout = Task {
  try? await Task.sleep(for: .seconds(5))
  sink.finish()
 }
 defer { timeout.cancel() }

 bridge.start(options: options) { event in sink.yield(event) }
 var iter = events.makeAsyncIterator()

 let store = ChatStore()
 store.fixtureMode = true
 let initial = try #require(await iter.next())
 #expect(initial.type == "unconfigured")
 #expect(initial.models == [])
 store.receive(initial)
 #expect(store.session.phase == .unconfigured)
 #expect(!store.session.canSend)
 #expect(store.session.canOpenHistory)

 try OpenRouterClient.saveConfig(key: "sk-or-test", to: configURL)
 bridge.send(["type": "reloadConfig"])
 let updated = try #require(await iter.next())
 #expect(updated.type == "modelsUpdated")
 #expect(updated.models == OpenRouterClient.defaultModels)
 store.receive(updated)
 #expect(store.session.phase == .ready)
 #expect(store.session.canSend)
 #expect(store.session.selectedModel == OpenRouterClient.defaultModels[0].model)

 let start = Date()
 await withCheckedContinuation { continuation in
  bridge.close { continuation.resume() }
 }
 #expect(Date().timeIntervalSince(start) < 1.5)
}

@Test @MainActor func openRouterPreferencesPersistWithPrivatePermissionsAndManageModels() throws {
 let root=FileManager.default.temporaryDirectory.appendingPathComponent("mac-prefs-or-"+UUID().uuidString)
 try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
 defer {try? FileManager.default.removeItem(at:root)}
 let configURL=root.appendingPathComponent("openrouter.json")
 let prefs=Preferences(configURL:configURL)
 #expect(prefs.openRouterModels.count == 7)
 #expect(prefs.openRouterModels.first?.model == "deepseek/deepseek-v4.1-flash")
 prefs.openRouterKey="  sk-or-v1-test  "
 prefs.newModelInput="meta/muse-spark-open | Muse Spark Open"
 prefs.addOpenRouterModel()
 #expect(prefs.openRouterModels.count == 8)
 #expect(prefs.openRouterKey == "sk-or-v1-test")
 let attrs=try FileManager.default.attributesOfItem(atPath:configURL.path)
 let perms=(attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
 #expect((perms & 0o777) == 0o600)
 let reloaded=Preferences(configURL:configURL)
 #expect(reloaded.openRouterKey == "sk-or-v1-test")
 #expect(reloaded.openRouterModels.contains{$0.model == "meta/muse-spark-open" && $0.displayName == "Muse Spark Open"})
 reloaded.removeOpenRouterModel("meta/muse-spark-open")
 #expect(!reloaded.openRouterModels.contains{$0.model == "meta/muse-spark-open"})
}

@Test @MainActor func statusMenuKeepsShortcutsAndAddsAbout() {
 #expect(AppDelegate.statusMenuSpec.map(\.title) == ["Show SpeedChat","New Chat","History","Settings…","About SpeedChat","Quit SpeedChat"])
 #expect(AppDelegate.statusMenuSpec.map(\.key) == ["","n","k",",","","q"])
 #expect(AppDelegate.statusMenuSpec.map(\.action) == [#selector(AppDelegate.showFromMenu),#selector(AppDelegate.newChat),#selector(AppDelegate.showHistory),#selector(AppDelegate.showSettings),#selector(AppDelegate.showAbout),#selector(AppDelegate.quit)])
}

private func visibleDate(_ value:String)->String {
 value.replacingOccurrences(of:"\u{202F}",with:" ").replacingOccurrences(of:"\u{00A0}",with:" ")
}

@Test func aboutInfoFormatsVersionBuildAndRealTimestamp() throws {
 let pacific=try #require(TimeZone(identifier:"America/Los_Angeles"))
 let eastern=try #require(TimeZone(identifier:"America/New_York"))
 let locale=Locale(identifier:"en_US")
 func shown(_ raw:String,_ zone:TimeZone)->String {
  visibleDate(AboutInfo.make(name:"SpeedChat",version:"1.1.5",build:"7",buildDate:raw,timeZone:zone,locale:locale).buildDateLine)
 }
 let stamped=AboutInfo.make(name:"SpeedChat",version:"1.1.5",build:"7",buildDate:"2026-11-16T03:34:00Z",timeZone:pacific,locale:locale)
 #expect(stamped.versionLine == "Version 1.1.5 (7)")
 #expect(stamped.copyright == nil)
 #expect(visibleDate(stamped.buildDateLine) == "Built Nov 15, 2026 at 7:34 PM PST")
 #expect(shown("2026-11-16T03:07:00Z",eastern) == "Built Nov 15, 2026 at 10:07 PM EST")
 #expect(shown("2026-07-16T02:34:00Z",pacific) == "Built Jul 15, 2026 at 7:34 PM PDT")
 #expect(AboutInfo.make(name:"SpeedChat",version:"1.1.5",build:"7",buildDate:"2026-11-16T03:07:00Z",copyright:"  Copyright © 2026 Dana Pellerin  ",timeZone:pacific,locale:locale).copyright == "Copyright © 2026 Dana Pellerin")
 #expect(AboutInfo.make(name:"SpeedChat",version:nil,build:nil,buildDate:nil,copyright:"   ").copyright == nil)
 #expect(shown("  2026-11-16T03:07:00-08:00 ",pacific) == "Built Nov 16, 2026 at 3:07 AM PST")
 let versionOnly=AboutInfo.make(name:"SpeedChat",version:"1.2.0",build:" ",buildDate:"")
 #expect(versionOnly.versionLine == "Version 1.2.0")
 #expect(versionOnly.buildDateLine == "Development build")
 let missing=AboutInfo.make(name:" ",version:nil,build:nil,buildDate:nil)
 #expect(missing == AboutInfo(name:"SpeedChat",versionLine:"Development",buildDateLine:"Development build",copyright:nil))
 let unreadable=AboutInfo.make(name:nil,version:"1.1.5",build:"7",buildDate:"yesterday")
 #expect(unreadable.versionLine == "Version 1.1.5 (7)")
 #expect(unreadable.buildDateLine == "Build date unavailable")
}

@Test func aboutInfoReadsInfoPlistAndOmitsMissingBuildDate() throws {
 var roots=[URL]()
 defer {for root in roots {try? FileManager.default.removeItem(at:root)}}
 func bundle(_ name:String,_ plist:String) throws -> Bundle {
  let root=FileManager.default.temporaryDirectory.appendingPathComponent(name+"-"+UUID().uuidString+".app")
  try FileManager.default.createDirectory(at:root.appendingPathComponent("Contents"),withIntermediateDirectories:true)
  roots.append(root)
  try plist.write(to:root.appendingPathComponent("Contents/Info.plist"),atomically:true,encoding:.utf8)
  return try #require(Bundle(url:root))
 }
 let stamped=try bundle("about-stamped","""
 <?xml version="1.0" encoding="UTF-8"?>
 <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
 <plist version="1.0"><dict>
 <key>CFBundleDisplayName</key><string>SpeedChat</string>
 <key>CFBundleName</key><string>Ignored</string>
 <key>CFBundleShortVersionString</key><string>9.9.9</string>
 <key>CFBundleVersion</key><string>42</string>
 <key>SpeedChatBuildDate</key><string>2026-01-02T15:04:00Z</string>
 <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Dana Pellerin</string>
 </dict></plist>
 """)
 let pacific=try #require(TimeZone(identifier:"America/Los_Angeles"))
 let info=AboutInfo.current(bundle:stamped,timeZone:pacific,locale:Locale(identifier:"en_US"))
 #expect(info.name == "SpeedChat")
 #expect(info.versionLine == "Version 9.9.9 (42)")
 #expect(visibleDate(info.buildDateLine) == "Built Jan 2, 2026 at 7:04 AM PST")
 #expect(info.copyright == "Copyright © 2026 Dana Pellerin")
 let development=try bundle("about-dev","""
 <?xml version="1.0" encoding="UTF-8"?>
 <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
 <plist version="1.0"><dict>
 <key>CFBundleName</key><string>SpeedChat Dev</string>
 </dict></plist>
 """)
 #expect(AboutInfo.current(bundle:development) == AboutInfo(name:"SpeedChat Dev",versionLine:"Development",buildDateLine:"Development build",copyright:nil))
}

@MainActor @Test func panelRetriesFailedOpenRouterTurnAndIgnoresStaleExecutionEvents() throws {
 let store=ChatStore()
 store.fixtureMode=true
 store.session.receive(BridgeEvent(type:"ready",model:"example/router"))
 store.draft="A router prompt"
 store.send()
 let firstExecutionID=try #require(store.session.executionID)
 store.session.receive(BridgeEvent(type:"error",message:"OpenRouter request failed.",executionID:firstExecutionID))
 #expect(store.session.canRetry)
 store.retry()
 let retryExecutionID=try #require(store.session.executionID)
 #expect(retryExecutionID != firstExecutionID)
 #expect(store.fixtureCommands.suffix(2).allSatisfy { $0["type"] == "send" && $0["text"] == "A router prompt" })
 #expect(store.session.messages.map(\.text) == ["A router prompt","A router prompt"])

 // Stale events from the earlier failed execution cannot affect the active retry.
 store.session.receive(BridgeEvent(type:"delta",itemId:"late",delta:"Stale",executionID:firstExecutionID))
 store.session.receive(BridgeEvent(type:"done",executionID:firstExecutionID))
 #expect(store.session.streaming)
 #expect(store.session.messages.map(\.text) == ["A router prompt","A router prompt"])
}

@Test func savedConversationReachesPanelWhileUnconfigured() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let stateURL = root.appendingPathComponent("state.json")
    let saved = ChatMessage(id: "saved", role: "assistant", text: "Try Eagle Trail.")
    try StateStore.save(model: "anthropic/claude-sonnet-4.6", to: stateURL, messages: [saved])

    let bridge = BridgeProcess()
    let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
    let timeout = Task {
        try? await Task.sleep(for: .seconds(5))
        sink.finish()
    }
    defer { timeout.cancel() }
    bridge.start(options: ChatClientOptions(
        openRouterConfigURL: root.appendingPathComponent("openrouter.json"), stateURL: stateURL, env: [:]
    )) { event in sink.yield(event) }
    var stream = events.makeAsyncIterator()
    let initial = await stream.next()
    await withCheckedContinuation { continuation in
        bridge.close { continuation.resume() }
    }
    #expect(initial?.type == "unconfigured")
    #expect(initial?.messages == [saved])
    #expect(initial?.models == [])
}
