import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import ChatCore
@testable import SpeedChat

private func makeSyntheticPNG(width: Int = 32, height: Int = 24, r: UInt8 = 40, g: UInt8 = 120, b: UInt8 = 220) throws -> Data {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    for y in 0..<height {
        for x in 0..<width {
            let offset = y * bytesPerRow + x * 4
            pixels[offset] = r
            pixels[offset + 1] = g
            pixels[offset + 2] = b
            pixels[offset + 3] = 255
        }
    }
    let ctx = try #require(CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
    return data as Data
}

@Test @MainActor func pasteboardExtractorHandlesBrowserCopyFinderFilesMixedAndPlainText() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-pb-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let pngData = try makeSyntheticPNG()
    let imageURL = dir.appendingPathComponent("screenshot.png")
    let pdfURL = dir.appendingPathComponent("report.pdf")
    try pngData.write(to: imageURL)
    try Data("%PDF-1.4".utf8).write(to: pdfURL)

    // 1. Browser "Copy Image": PNG + TIFF + companion URL + string -> single image data payload
    let browserItem = NSPasteboardItem()
    browserItem.setData(pngData, forType: .png)
    browserItem.setData(pngData, forType: .tiff)
    browserItem.setString("https://example.com/photo.png", forType: .URL)
    browserItem.setString("https://example.com/photo.png", forType: .string)

    let browserPayload = try #require(PasteboardImageExtractor.extractForPaste(items: [browserItem]))
    #expect(browserPayload.fileURLs.isEmpty)
    #expect(browserPayload.imageData.count == 1)
    #expect(browserPayload.imageData[0] == pngData)

    // 2. Finder "Copy" of image file + companion filename + icon TIFF -> file URL only (no duplicate icon)
    let finderItem = NSPasteboardItem()
    finderItem.setString(imageURL.absoluteString, forType: .fileURL)
    finderItem.setString("screenshot.png", forType: .string)
    finderItem.setData(pngData, forType: .tiff)

    let finderPayload = try #require(PasteboardImageExtractor.extractForPaste(items: [finderItem]))
    #expect(finderPayload.fileURLs.map(\.standardizedFileURL) == [imageURL.standardizedFileURL])
    #expect(finderPayload.imageData.isEmpty)

    // 3. Mixed Finder copy (image + PDF) -> both URLs returned so batch normalizer stages image & skips PDF
    let imgItem = NSPasteboardItem()
    imgItem.setString(imageURL.absoluteString, forType: .fileURL)
    let pdfItem = NSPasteboardItem()
    pdfItem.setString(pdfURL.absoluteString, forType: .fileURL)

    let mixedPaste = try #require(PasteboardImageExtractor.extractForPaste(items: [imgItem, pdfItem]))
    #expect(mixedPaste.fileURLs.count == 2)
    let mixedDrop = try #require(PasteboardImageExtractor.extractForDrop(items: [imgItem, pdfItem]))
    #expect(mixedDrop.fileURLs.count == 2)

    // 4. Plain text only -> nil for both paste and drop
    let textItem = NSPasteboardItem()
    textItem.setString("Just plain text", forType: .string)
    #expect(PasteboardImageExtractor.extractForPaste(items: [textItem]) == nil)
    #expect(PasteboardImageExtractor.extractForDrop(items: [textItem]) == nil)
    #expect(!PasteboardImageExtractor.canAcceptDrop(items: [textItem]))

    // 5. Non-image file URL only (PDF + filename) -> nil for paste (falls through to plain text),
    //    but non-nil for drop so dropping a PDF shows the non-blocking unsupported notice.
    let pdfOnlyItem = NSPasteboardItem()
    pdfOnlyItem.setString(pdfURL.absoluteString, forType: .fileURL)
    pdfOnlyItem.setString("report.pdf", forType: .string)

    #expect(PasteboardImageExtractor.extractForPaste(items: [pdfOnlyItem]) == nil)
    #expect(PasteboardImageExtractor.canAcceptDrop(items: [pdfOnlyItem]))
    let pdfDrop = try #require(PasteboardImageExtractor.extractForDrop(items: [pdfOnlyItem]))
    #expect(pdfDrop.fileURLs.map(\.standardizedFileURL) == [pdfURL.standardizedFileURL])
}

@Test @MainActor func composerTextViewPastePrecedenceAndMenuValidation() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-composer-paste-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let pngData = try makeSyntheticPNG()
    let imageURL = dir.appendingPathComponent("diagram.png")
    let pdfURL = dir.appendingPathComponent("spec.pdf")
    try pngData.write(to: imageURL)
    try Data("%PDF-1.4".utf8).write(to: pdfURL)

    let store = ChatStore()
    let textView = ComposerTextView()
    textView.isRichText = false
    textView.isEditable = true
    textView.onAttachImages = { payload in store.attachPasteboardPayload(payload) }

    var fallbackPasteCount = 0
    textView.fallbackPaste = { _ in
        fallbackPasteCount += 1
        textView.insertText("pasted plain text", replacementRange: NSRange(location: textView.string.count, length: 0))
    }

    // 1. Image-only clipboard validates Edit -> Paste even though isRichText == false
    let screenshotItem = NSPasteboardItem()
    screenshotItem.setData(pngData, forType: .png)
    textView.pasteboardItemsProvider = { [screenshotItem] }
    let pasteMenuItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    #expect(textView.validateUserInterfaceItem(pasteMenuItem))

    // 2. Browser copy (image + companion URL & text) attaches image without pasting companion text
    let browserItem = NSPasteboardItem()
    browserItem.setData(pngData, forType: .png)
    browserItem.setString("https://example.com/diagram.png", forType: .URL)
    browserItem.setString("https://example.com/diagram.png", forType: .string)
    textView.pasteboardItemsProvider = { [browserItem] }
    textView.paste(nil)

    #expect(store.draftAttachments.count == 1)
    #expect(textView.string.isEmpty)
    #expect(fallbackPasteCount == 0)

    // 3. Mixed Finder copy (image + PDF + companion filenames) stages image, shows skip notice, no text pasted
    let imgFileItem = NSPasteboardItem()
    imgFileItem.setString(imageURL.absoluteString, forType: .fileURL)
    imgFileItem.setString("diagram.png", forType: .string)
    let pdfFileItem = NSPasteboardItem()
    pdfFileItem.setString(pdfURL.absoluteString, forType: .fileURL)
    pdfFileItem.setString("spec.pdf", forType: .string)
    textView.pasteboardItemsProvider = { [imgFileItem, pdfFileItem] }
    textView.paste(nil)

    #expect(store.draftAttachments.count == 2)
    #expect(store.attachmentNotice?.contains("unsupported") == true)
    #expect(textView.string.isEmpty)
    #expect(fallbackPasteCount == 0)

    // 4. Plain text clipboard delegates to plain-text paste
    let textItem = NSPasteboardItem()
    textItem.setString("hello world", forType: .string)
    textView.pasteboardItemsProvider = { [textItem] }
    textView.paste(nil)

    #expect(store.draftAttachments.count == 2)
    #expect(fallbackPasteCount == 1)
    #expect(textView.string == "pasted plain text")

    // 5. Non-image file URL only delegates to plain-text paste
    textView.pasteboardItemsProvider = { [pdfFileItem] }
    textView.paste(nil)

    #expect(store.draftAttachments.count == 2)
    #expect(fallbackPasteCount == 2)
}

@Test @MainActor func composerAndStoreDropStagingEnforcesFiveImageLimitAndSkipNotice() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-drop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    var dropItems = [NSPasteboardItem]()
    let pdfURL = dir.appendingPathComponent("notes.pdf")
    try Data("%PDF-1.4".utf8).write(to: pdfURL)
    let pdfItem = NSPasteboardItem()
    pdfItem.setString(pdfURL.absoluteString, forType: .fileURL)

    for index in 0..<6 {
        if index == 2 {
            dropItems.append(pdfItem)
        }
        let url = dir.appendingPathComponent("img-\(index).png")
        try makeSyntheticPNG(r: UInt8(index * 30)).write(to: url)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        dropItems.append(item)
    }

    let store = ChatStore()
    let textView = ComposerTextView()
    textView.onAttachImages = { payload in store.attachPasteboardPayload(payload) }
    textView.onDropTargetChanged = { active in store.setDropTargeted(active, source: .composer) }

    // Plain-text drag is not intercepted
    let plainTextItem = NSPasteboardItem()
    plainTextItem.setString("dragged text", forType: .string)
    #expect(textView.handleDropEntered(items: [plainTextItem]) == nil)
    #expect(!store.isDropTargeted)

    // Panel -> Composer drag handoff does not flicker drop-target state
    store.setDropTargeted(true, source: .panel)
    #expect(store.isDropTargeted)
    #expect(textView.handleDropEntered(items: dropItems) == .copy)
    #expect(store.isDropTargeted)
    store.setDropTargeted(false, source: .panel)
    #expect(store.isDropTargeted)

    // Performing drop stages 5 valid images, skips 1 over limit + 1 unsupported PDF, and clears highlight
    #expect(textView.handlePerformDrop(items: dropItems))
    #expect(!store.isDropTargeted)
    #expect(store.draftAttachments.count == 5)
    let notice = try #require(store.attachmentNotice)
    #expect(notice.contains("max 5 per message"))
    #expect(notice.contains("unsupported"))
}

@Test @MainActor func panelDropHostingViewStagesImageDataAndRejectsDropsInHistory() throws {
    let pngData = try makeSyntheticPNG(width: 48, height: 32)
    let imageDataItem = NSPasteboardItem()
    imageDataItem.setData(pngData, forType: .png)

    let store = ChatStore()
    let hostingView = PanelDropHostingView(rootView: EmptyView())
    hostingView.canAcceptDrop = { !store.showingHistory }
    hostingView.onDropTargetChanged = { active in store.setDropTargeted(active, source: .panel) }
    hostingView.onAttachImages = { payload in store.attachPasteboardPayload(payload) }

    // 1. Registered for image and file URL dragged types
    #expect(hostingView.registeredDraggedTypes.contains(.fileURL))
    #expect(hostingView.registeredDraggedTypes.contains(.png))
    #expect(hostingView.registeredDraggedTypes.contains(.tiff))

    // 2. Dragging image data onto panel sets drop-target feedback and stages image on drop
    #expect(hostingView.handleDropEntered(items: [imageDataItem]) == .copy)
    #expect(store.isDropTargeted)
    #expect(hostingView.handlePerformDrop(items: [imageDataItem]))
    #expect(!store.isDropTargeted)
    #expect(store.draftAttachments.count == 1)

    // 3. Drag exit clears drop-target feedback
    #expect(hostingView.handleDropEntered(items: [imageDataItem]) == .copy)
    #expect(store.isDropTargeted)
    hostingView.handleDropExited()
    #expect(!store.isDropTargeted)

    // 4. Drops are rejected while History view is open
    store.showingHistory = true
    #expect(hostingView.handleDropEntered(items: [imageDataItem]) == [])
    #expect(!store.isDropTargeted)
    #expect(!hostingView.handlePerformDrop(items: [imageDataItem]))
    #expect(store.draftAttachments.count == 1)
}


