import AppKit
import ChatCore
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct PasteboardImagePayload: Equatable, Sendable {
    var fileURLs: [URL] = []
    var imageData: [Data] = []

    var isEmpty: Bool {
        fileURLs.isEmpty && imageData.isEmpty
    }
}

enum PasteboardImageExtractor {
    private static let preferredImageTypes: [NSPasteboard.PasteboardType] = {
        var types: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.webP.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            NSPasteboard.PasteboardType("public.heif"),
            NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.bmp.identifier),
            .tiff,
        ]
        return types
    }()

    static let draggedTypes: [NSPasteboard.PasteboardType] = [.fileURL] + preferredImageTypes

    /// Extracts image attachments for `⌘V` paste.
    /// Returns non-nil only when the pasteboard contains image data or at least one supported image file URL,
    /// so plain-text pastes (including Finder-copied non-image files) fall through to `super.paste`.
    static func extractForPaste(from pasteboard: NSPasteboard) -> PasteboardImagePayload? {
        extractForPaste(items: pasteboard.pasteboardItems ?? [])
    }

    static func extractForPaste(items: [NSPasteboardItem]) -> PasteboardImagePayload? {
        let payload = extractRaw(items: items)
        guard !payload.isEmpty else { return nil }
        if !payload.imageData.isEmpty {
            return payload
        }
        if payload.fileURLs.contains(where: { ImageAttachmentNormalizer.isSupportedFileURL($0) }) {
            return payload
        }
        return nil
    }

    /// Extracts image attachments or dropped files for drag-and-drop.
    /// Accepts image data and file URLs (including unsupported files so the batch normalizer can
    /// stage valid images and surface the non-blocking skip notice), while leaving plain-text drags alone.
    static func extractForDrop(from pasteboard: NSPasteboard) -> PasteboardImagePayload? {
        extractForDrop(items: pasteboard.pasteboardItems ?? [])
    }

    static func extractForDrop(items: [NSPasteboardItem]) -> PasteboardImagePayload? {
        let payload = extractRaw(items: items)
        return payload.isEmpty ? nil : payload
    }

    static func canAcceptDrop(from pasteboard: NSPasteboard) -> Bool {
        canAcceptDrop(items: pasteboard.pasteboardItems ?? [])
    }

    static func canAcceptDrop(items: [NSPasteboardItem]) -> Bool {
        guard !items.isEmpty else { return false }
        for item in items {
            if fileURL(from: item) != nil {
                return true
            }
            if hasSupportedImageType(item) {
                return true
            }
        }
        return false
    }

    private static func extractRaw(items: [NSPasteboardItem]) -> PasteboardImagePayload {
        guard !items.isEmpty else {
            return PasteboardImagePayload()
        }
        var payload = PasteboardImagePayload()
        for item in items {
            if let url = fileURL(from: item) {
                payload.fileURLs.append(url)
                continue
            }
            if let data = imageData(from: item) {
                payload.imageData.append(data)
            }
        }
        return payload
    }

    private static func fileURL(from item: NSPasteboardItem) -> URL? {
        guard let raw = item.string(forType: .fileURL),
              let url = URL(string: raw),
              url.isFileURL else {
            return nil
        }
        return (url as NSURL).filePathURL ?? url.standardizedFileURL
    }

    private static func hasSupportedImageType(_ item: NSPasteboardItem) -> Bool {
        let available = Set(item.types)
        if preferredImageTypes.contains(where: { available.contains($0) }) {
            return true
        }
        return item.types.contains { type in
            guard let utType = UTType(type.rawValue) else { return false }
            return ImageAttachmentNormalizer.isSupportedContentType(utType)
        }
    }

    private static func imageData(from item: NSPasteboardItem) -> Data? {
        for type in preferredImageTypes {
            if let data = item.data(forType: type), !data.isEmpty {
                return data
            }
        }
        for type in item.types {
            guard let utType = UTType(type.rawValue),
                  ImageAttachmentNormalizer.isSupportedContentType(utType),
                  let data = item.data(forType: type),
                  !data.isEmpty else {
                continue
            }
            return data
        }
        return nil
    }
}

@MainActor struct ImageDropTargetController {
    private(set) var isActive = false

    mutating func entered(
        items: [NSPasteboardItem],
        canAccept: Bool,
        onDropTargetChanged: ((Bool) -> Void)?
    ) -> Bool {
        guard canAccept, PasteboardImageExtractor.canAcceptDrop(items: items) else {
            exited(onDropTargetChanged: onDropTargetChanged)
            return false
        }
        isActive = true
        onDropTargetChanged?(true)
        return true
    }

    mutating func exited(onDropTargetChanged: ((Bool) -> Void)?) {
        guard isActive else { return }
        isActive = false
        onDropTargetChanged?(false)
    }

    mutating func perform(
        items: [NSPasteboardItem],
        canAccept: Bool,
        onDropTargetChanged: ((Bool) -> Void)?,
        onAttachImages: ((PasteboardImagePayload) -> Void)?
    ) -> Bool {
        isActive = false
        onDropTargetChanged?(false)
        guard canAccept,
              let payload = PasteboardImageExtractor.extractForDrop(items: items) else {
            return false
        }
        onAttachImages?(payload)
        return true
    }
}

@MainActor final class PanelDropHostingView<Content: View>: NSHostingView<Content> {
    var canAcceptDrop: () -> Bool = { true }
    var onDropTargetChanged: ((Bool) -> Void)?
    var onAttachImages: ((PasteboardImagePayload) -> Void)?
    private var dropController = ImageDropTargetController()

    required init(rootView: Content) {
        super.init(rootView: rootView)
        registerForDraggedTypes(PasteboardImageExtractor.draggedTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func handleDropEntered(items: [NSPasteboardItem]) -> NSDragOperation {
        dropController.entered(items: items, canAccept: canAcceptDrop(), onDropTargetChanged: onDropTargetChanged) ? .copy : []
    }

    func handleDropExited() {
        dropController.exited(onDropTargetChanged: onDropTargetChanged)
    }

    func handlePerformDrop(items: [NSPasteboardItem]) -> Bool {
        dropController.perform(
            items: items,
            canAccept: canAcceptDrop(),
            onDropTargetChanged: onDropTargetChanged,
            onAttachImages: onAttachImages
        )
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleDropEntered(items: sender.draggingPasteboard.pasteboardItems ?? [])
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        handleDropEntered(items: sender.draggingPasteboard.pasteboardItems ?? [])
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        handleDropExited()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        canAcceptDrop() && PasteboardImageExtractor.canAcceptDrop(from: sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        handlePerformDrop(items: sender.draggingPasteboard.pasteboardItems ?? [])
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        handleDropExited()
    }
}

