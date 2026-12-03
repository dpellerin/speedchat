import Testing
import Foundation
@testable import ChatCore

@Test func stateRoundTripsWithPrivatePermissions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-state-test-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("nested/state.json")
    try StateStore.save(model: "anthropic/claude-sonnet-4.6", to: url)
    let loaded = StateStore.load(from: url)
    #expect(loaded?.model == "anthropic/claude-sonnet-4.6")
    #expect(loaded?.version == PersistedState.currentVersion)
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
    #expect((perms & 0o777) == 0o600)
}

@Test func macStateIsIsolatedFromXDGAndSupportsTestIsolation() {
    let defaultPath = StateStore.stateURL(env: ["XDG_STATE_HOME": "/do-not-use"]).path
    #expect(defaultPath.hasSuffix("/Library/Application Support/SpeedChat/state.json"))
    #expect(StateStore.stateURL(env: ["SPEEDCHAT_STATE_DIR": "/tmp/mac-test"]).path == "/tmp/mac-test/state.json")
}

@Test func olderChatPolicyStateIsNotResumed() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-old-state-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("state.json")
    try "{\"version\":1,\"model\":\"deepseek/deepseek-v4.1-flash\",\"updatedAt\":\"2026-01-01T00:00:00Z\"}".write(to: url, atomically: true, encoding: .utf8)
    #expect(StateStore.load(from: url) == nil)
    #expect(StateStore.load(from: root.appendingPathComponent("missing.json")) == nil)
}

@Test func friendlyErrorMessagePreservesReadableDetailsWithoutCodexRewrites() {
    #expect(StateStore.friendlyErrorMessage("unauthorized") == "unauthorized")
    #expect(StateStore.friendlyErrorMessage("usageLimitExceeded") == "usageLimitExceeded")
    #expect(StateStore.friendlyErrorMessage("model is unavailable") == "model is unavailable")
    #expect(StateStore.friendlyErrorMessage("  Network   timeout \n occurred ") == "Network timeout occurred")
    #expect(StateStore.friendlyErrorMessage("   ") == "Something went wrong.")
}
