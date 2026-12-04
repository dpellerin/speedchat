import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ChatCore

private func makeSyntheticCGImage(
    width: Int,
    height: Int,
    red: UInt8 = 40,
    green: UInt8 = 120,
    blue: UInt8 = 210,
    alpha: UInt8 = 255,
    transparentCorner: Bool = false
) throws -> CGImage {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    for y in 0..<height {
        for x in 0..<width {
            let offset = y * bytesPerRow + x * 4
            let pixelAlpha: UInt8 = (transparentCorner && x < max(1, width / 4) && y < max(1, height / 4)) ? 0 : alpha
            let premulRed = UInt8((Int(red) * Int(pixelAlpha)) / 255)
            let premulGreen = UInt8((Int(green) * Int(pixelAlpha)) / 255)
            let premulBlue = UInt8((Int(blue) * Int(pixelAlpha)) / 255)
            pixels[offset] = premulRed
            pixels[offset + 1] = premulGreen
            pixels[offset + 2] = premulBlue
            pixels[offset + 3] = pixelAlpha
        }
    }
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
    let ctx = try #require(CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: bitmapInfo.rawValue
    ))
    return try #require(ctx.makeImage())
}

private func encodeSyntheticImage(
    _ image: CGImage,
    type: UTType,
    properties: [CFString: Any] = [:]
) throws -> Data {
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, properties.isEmpty ? nil : properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
        throw NSError(domain: "ImageAttachmentTests", code: 1)
    }
    return data as Data
}

private func makeAnimatedGIF(width: Int = 32, height: Int = 24) throws -> Data {
    let frame1 = try makeSyntheticCGImage(width: width, height: height, red: 255, green: 0, blue: 0)
    let frame2 = try makeSyntheticCGImage(width: width, height: height, red: 0, green: 255, blue: 0)
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil))
    let gifProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
    CGImageDestinationSetProperties(destination, gifProps as CFDictionary)
    let frameProps: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
    CGImageDestinationAddImage(destination, frame1, frameProps as CFDictionary)
    CGImageDestinationAddImage(destination, frame2, frameProps as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

@Test func imageNormalizerConvertsSupportedFormatsAndChoosesPngVsJpeg() throws {
    let opaque = try makeSyntheticCGImage(width: 64, height: 48)
    let transparent = try makeSyntheticCGImage(width: 64, height: 48, transparentCorner: true)

    let transparentPNG = try encodeSyntheticImage(transparent, type: .png)
    let normalizedTransparent = try ImageAttachmentNormalizer.normalize(data: transparentPNG)
    #expect(normalizedTransparent.mediaType == "image/png")
    #expect(normalizedTransparent.width == 64)
    #expect(normalizedTransparent.height == 48)
    #expect(normalizedTransparent.byteSize == normalizedTransparent.data.count)

    let formats: [UTType] = [.png, .jpeg, .tiff, .bmp, .gif, .heic]
    for format in formats {
        guard let encoded = try? encodeSyntheticImage(opaque, type: format) else { continue }
        let normalized = try ImageAttachmentNormalizer.normalize(data: encoded)
        #expect(normalized.mediaType == "image/jpeg")
        #expect(normalized.width == 64)
        #expect(normalized.height == 48)
    }
}

@Test func imageNormalizerBakesExifOrientationAndStripsGpsAndCameraMetadata() throws {
    let landscape = try makeSyntheticCGImage(width: 80, height: 40)
    let metadata: [CFString: Any] = [
        kCGImagePropertyOrientation: 6, // 90 deg CW -> visual 40x80
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Canon",
            kCGImagePropertyTIFFModel: "EOS R5",
        ],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 37.7749,
            kCGImagePropertyGPSLongitude: 122.4194,
        ],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifUserComment: "secret-note",
        ],
    ]
    let jpegWithExif = try encodeSyntheticImage(landscape, type: .jpeg, properties: metadata)
    let normalized = try ImageAttachmentNormalizer.normalize(data: jpegWithExif)

    #expect(normalized.mediaType == "image/jpeg")
    #expect(normalized.width == 40)
    #expect(normalized.height == 80)

    let outSource = try #require(CGImageSourceCreateWithData(normalized.data as CFData, nil))
    let props = CGImageSourceCopyPropertiesAtIndex(outSource, 0, nil) as? [CFString: Any] ?? [:]
    #expect(props[kCGImagePropertyGPSDictionary] == nil)
    let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
    #expect(exif?[kCGImagePropertyExifUserComment] == nil)
    let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect(tiff?[kCGImagePropertyTIFFMake] == nil)
    #expect(tiff?[kCGImagePropertyTIFFModel] == nil)
    if let orientation = props[kCGImagePropertyOrientation] as? Int {
        #expect(orientation == 1)
    }
}

@Test func imageNormalizerFlattensAnimatedGifToStaticFirstFrame() throws {
    let gifData = try makeAnimatedGIF(width: 40, height: 30)
    let inSource = try #require(CGImageSourceCreateWithData(gifData as CFData, nil))
    #expect(CGImageSourceGetCount(inSource) == 2)

    let normalized = try ImageAttachmentNormalizer.normalize(data: gifData)
    let outSource = try #require(CGImageSourceCreateWithData(normalized.data as CFData, nil))
    #expect(CGImageSourceGetCount(outSource) == 1)
    #expect(normalized.width == 40)
    #expect(normalized.height == 30)
}

@Test func imageNormalizerDownscalesLongestEdgeToAtMost1536WithoutUpscalingSmallImages() throws {
    let large = try makeSyntheticCGImage(width: 3072, height: 1536)
    let largeData = try encodeSyntheticImage(large, type: .png)
    let normalizedLarge = try ImageAttachmentNormalizer.normalize(data: largeData)
    #expect(normalizedLarge.width == 1536)
    #expect(normalizedLarge.height == 768)

    let small = try makeSyntheticCGImage(width: 200, height: 100)
    let smallData = try encodeSyntheticImage(small, type: .png)
    let normalizedSmall = try ImageAttachmentNormalizer.normalize(data: smallData)
    #expect(normalizedSmall.width == 200)
    #expect(normalizedSmall.height == 100)
}

@Test func imageNormalizerBatchEnforcesFiveImageCapAndSummarizesSkippedFiles() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-img-batch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let validImage = try encodeSyntheticImage(try makeSyntheticCGImage(width: 32, height: 32), type: .png)
    var urls = [URL]()
    for i in 0..<6 {
        let u = dir.appendingPathComponent("img-\(i).png")
        try validImage.write(to: u)
        urls.append(u)
    }
    let pdfURL = dir.appendingPathComponent("doc.pdf")
    try Data("%PDF-1.4".utf8).write(to: pdfURL)
    let corruptURL = dir.appendingPathComponent("broken.png")
    try Data("not-a-real-png".utf8).write(to: corruptURL)

    let mixed = [pdfURL, corruptURL] + urls
    let result = ImageAttachmentNormalizer.normalizeBatch(fileURLs: mixed, existingCount: 0)
    #expect(result.accepted.count == 5)
    #expect(result.skippedUnsupported == 1)
    #expect(result.skippedCorrupt == 1)
    #expect(result.skippedOverLimit == 1)
    let notice = try #require(result.notice)
    #expect(notice.contains("unsupported"))
    #expect(notice.contains("max 5"))
}

@Test func imageNormalizerBatchClassifiesUnsupportedItemsBeforeOverLimitWhenAtCap() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-img-cap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let validImage = try encodeSyntheticImage(try makeSyntheticCGImage(width: 32, height: 32), type: .png)
    var validURLs = [URL]()
    for i in 0..<5 {
        let u = dir.appendingPathComponent("img-\(i).png")
        try validImage.write(to: u)
        validURLs.append(u)
    }
    let pdfURL = dir.appendingPathComponent("doc.pdf")
    try Data("%PDF-1.4".utf8).write(to: pdfURL)

    // 5 valid images followed by a PDF in one batch -> PDF is unsupported, not over-limit
    let trailingPDF = ImageAttachmentNormalizer.normalizeBatch(fileURLs: validURLs + [pdfURL], existingCount: 0)
    #expect(trailingPDF.accepted.count == 5)
    #expect(trailingPDF.skippedUnsupported == 1)
    #expect(trailingPDF.skippedOverLimit == 0)

    // Already at 5 staged images: dropping a PDF + a valid image classifies each accurately
    let atCapFiles = ImageAttachmentNormalizer.normalizeBatch(fileURLs: [pdfURL, validURLs[0]], existingCount: 5)
    #expect(atCapFiles.accepted.isEmpty)
    #expect(atCapFiles.skippedUnsupported == 1)
    #expect(atCapFiles.skippedOverLimit == 1)

    // Already at 5 staged images for dataItems: non-image data is unsupported, valid PNG is over-limit
    let atCapData = ImageAttachmentNormalizer.normalizeBatch(
        dataItems: [Data("%PDF-1.4".utf8), validImage],
        existingCount: 5
    )
    #expect(atCapData.accepted.isEmpty)
    #expect(atCapData.skippedUnsupported == 1)
    #expect(atCapData.skippedOverLimit == 1)
}

@Test func chatMessageDecodesLegacyJsonWithoutAttachmentsAndPersistsPrivately() throws {
    let legacyJSON = Data(#"{"id":"u1","role":"user","text":"Hello legacy"}"#.utf8)
    let decodedLegacy = try JSONDecoder().decode(ChatMessage.self, from: legacyJSON)
    #expect(decodedLegacy.attachments.isEmpty)

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-img-persist-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let rawPNG = try encodeSyntheticImage(try makeSyntheticCGImage(width: 48, height: 32, transparentCorner: true), type: .png)
    let draft = try ImageAttachmentNormalizer.normalize(data: rawPNG, id: "att-1")

    let conversationId = "conv-123"
    let savedMeta = try StateStore.saveAttachment(draft, conversationId: conversationId, stateURL: stateURL)
    #expect(savedMeta == draft.metadata)

    let fileURL = try #require(StateStore.attachmentURL(conversationId: conversationId, attachment: savedMeta, stateURL: stateURL))
    #expect(fileURL.path.hasSuffix("attachments/conv-123/att-1.png"))
    #expect(FileManager.default.fileExists(atPath: fileURL.path))

    let fileMode = (try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber)?.intValue
    let convDirMode = (try FileManager.default.attributesOfItem(atPath: fileURL.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber)?.intValue
    let rootDirMode = (try FileManager.default.attributesOfItem(atPath: StateStore.attachmentsDirectory(stateURL: stateURL).path)[.posixPermissions] as? NSNumber)?.intValue
    #expect(fileMode == 0o600)
    #expect(convDirMode == 0o700)
    #expect(rootDirMode == 0o700)

    let loadedBytes = StateStore.loadAttachmentData(conversationId: conversationId, attachment: savedMeta, stateURL: stateURL)
    #expect(loadedBytes == draft.data)

    #expect(StateStore.attachmentURL(conversationId: "../escape", attachment: savedMeta, stateURL: stateURL) == nil)
}

@Test func chatClientPersistsAttachmentsAndSerializesMultimodalOpenRouterPayload() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-img-send-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test-key",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )

    final class Capture: @unchecked Sendable {
        let lock = NSLock()
        var bodies: [[String: Any]] = []
        func record(_ data: Data) {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                lock.lock(); bodies.append(obj); lock.unlock()
            }
        }
        func snapshot() -> [[String: Any]] {
            lock.lock(); defer { lock.unlock() }; return bodies
        }
    }
    let capture = Capture()

    let fetch: OpenRouterFetch = { request in
        if let body = request.httpBody { capture.record(body) }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield(#"data: {"choices":[{"delta":{"content":"Looks like a blue box."}}]}"#)
            continuation.yield("data: [DONE]")
            continuation.finish()
        }
        return OpenRouterHTTPResponse(statusCode: 200, lines: stream)
    }

    let client = ChatClient(options: ChatClientOptions(
        openRouterFetch: fetch,
        openRouterConfigURL: configURL,
        stateURL: stateURL
    ))
    _ = try await client.connect()

    let pngData = try encodeSyntheticImage(try makeSyntheticCGImage(width: 40, height: 40, transparentCorner: true), type: .png)
    let attachment = try ImageAttachmentNormalizer.normalize(data: pngData, id: "img-a")

    func sendAndAwait(_ text: String, attachments: [DraftImageAttachment] = [], id: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            client.onDone = { continuation.resume() }
            client.onError = { continuation.resume(throwing: $0) }
            Task {
                do {
                    try await client.send(text, attachments: attachments, userMessageId: id)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // Turn 1: image-only message (no text)
    try await sendAndAwait("", attachments: [attachment], id: "u-img-only")

    // Turn 2: text-only follow-up
    try await sendAndAwait("Thanks!", id: "u-text-only")

    let bodies = capture.snapshot()
    #expect(bodies.count == 2)

    // Verify Turn 1 payload has multimodal content array with image_url data URL and no empty text part
    let turn1Messages = try #require(bodies[0]["messages"] as? [[String: Any]])
    let turn1User = try #require(turn1Messages.last)
    #expect(turn1User["role"] as? String == "user")
    let turn1Content = try #require(turn1User["content"] as? [[String: Any]])
    #expect(turn1Content.count == 1)
    #expect(turn1Content[0]["type"] as? String == "image_url")
    let imageURLObj = try #require(turn1Content[0]["image_url"] as? [String: Any])
    let dataURL = try #require(imageURLObj["url"] as? String)
    #expect(dataURL.hasPrefix("data:image/png;base64,"))

    // Verify Turn 2 text-only user message is serialized as a plain string
    let turn2Messages = try #require(bodies[1]["messages"] as? [[String: Any]])
    let turn2User = try #require(turn2Messages.last)
    #expect(turn2User["content"] as? String == "Thanks!")

    // Verify saved conversation JSON stores metadata only (no base64) and file exists privately on disk
    let cid = try #require(client.conversationId)
    let saved = try #require(StateStore.loadConversation(id: cid, stateURL: stateURL))
    #expect(saved.messages.first?.attachments == [attachment.metadata])
    let savedFile = try #require(StateStore.attachmentURL(conversationId: cid, attachment: attachment.metadata, stateURL: stateURL))
    #expect(FileManager.default.fileExists(atPath: savedFile.path))
    let convJsonText = try String(contentsOf: StateStore.conversationsDirectory(stateURL: stateURL).appendingPathComponent("\(cid).json"), encoding: .utf8)
    #expect(!convJsonText.contains("data:image/"))
}

@Test func chatPromptAllowsViewingAttachedImagesWhileDisallowingImageGeneration() {
    let prompt = ChatPrompt.instructions.lowercased()
    #expect(!prompt.contains("text-only"))
    #expect(!prompt.contains("view images, files, or attachments"))
    #expect(prompt.contains("view and analyze images"))
    #expect(prompt.contains("image generation is not supported"))
}


