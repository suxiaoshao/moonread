import AISDKProvider
import AISDKProviderUtils
import MoonreadCoreBindings
import SwiftData
import UIKit
import XCTest

@testable import MoonreadAI

final class AICoverFetchTests: BookAIValueFixture {
    // S113: 下载内容按实际图像格式准入并记录 MIME，通用 MIME 可用、非图像拒绝；一个 PNG 正例及非图像反例。
    func testCompletedGenericMIMEImageKeepsActualFormatMetadata() async throws {
        let repository = try await AIRepository.open(inMemory: true)
        let owner = UUID().uuidString
        try await repository.create(.init(id: owner, title: "Image", listed: false))
        await AIImageStore.shared.bind(owner, repository: repository)
        defer { Task { await AIImageStore.shared.forget(owner) } }
        // Bytes, not the source suffix or server content-type, determine acceptance.
        let asset = try await AIImageStore.shared.prepareInput(pixels(), owner: owner)
        XCTAssertEqual(asset.attachment.mimeType, "image/png")
        var head = AIAgentHead()
        head.queue = [
            .init(
                text: "Sent image", mode: .steering,
                readingAttachments: [
                    .init(
                        kind: .image, origin: "fixture", title: "extensionless",
                        attachmentRef: asset.attachment.id)
                ])
        ]
        try await repository.commit(
            owner, head: head, assets: [asset], references: [asset.attachment.id])
        let metadata = try await repository.asset(asset.attachment.id, sessionID: owner)
        XCTAssertEqual(metadata.mimeType, "image/png")
        do {
            _ = try await AIImageStore.shared.prepareInput(Data("completed webpage".utf8), owner: owner)
            XCTFail("Completed non-image response")
        } catch {}
    }
}
