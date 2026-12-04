import AISDKProvider
import AISDKProviderUtils
import AuthenticationServices
import CryptoKit
import Foundation
import MoonreadCoreBindings
import Security
import SwiftData
import SwiftUI
import UIKit
import XCTest

@testable import Moonread
@testable import MoonreadAI

final class AIRequestPrivacyBookAITests: BookAIFixture {
    // S110: 附件只有明确加入的 occurrence 被发送；取消/删除草稿不隐含复用旧正文或封面。
    func testCurrentCoverDraftOwnsStagedValueAndExplicitOccurrences() async throws {
        let repository = try await AIRepository.open(inMemory: true)
        let suite = "AIFollowUp-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: AIAvailability.defaultsKey)
        let service = TestAI.service(
            repository: repository, defaults: defaults, storefront: .fixed("USA"))
        await service.load()
        XCTAssertTrue(service.availability.isAvailable)
        let made = await service.create()
        let value = try XCTUnwrap(made)
        let asset = try await AIImageStore.shared.prepareInput(pixels(), owner: value.id)
        await AIImageStore.shared.discardStaged(owner: value.id)
        let attachment = AIReadingAttachment(
            kind: .image, origin: "cover", title: "Current", attachmentRef: asset.attachment.id,
            imageOrigin: .currentCover)
        try await service.addReadingAttachment(value.id, attachment: attachment, staged: asset)
        try await service.addReadingAttachment(value.id, attachment: attachment)
        let occurrences = value.readingDraft
        XCTAssertEqual(occurrences.count, 2)
        XCTAssertNotEqual(occurrences[0].id, occurrences[1].id)
        service.removeReadingAttachment(value.id, attachmentID: occurrences[0].id)
        XCTAssertEqual(value.readingDraft.map(\.id), [occurrences[1].id])
        let rows = try await repository.sessions()
        XCTAssertTrue(rows.isEmpty)
        let bytes = try await AIImageStore.shared.read(owner: value.id, ref: asset.attachment.id)
        XCTAssertEqual(bytes, asset.bytes)
    }

    // S121: 初始及重定向请求遵守 Referer/敏感头隔离，不跨目的地泄露凭据；保留同源/跨源边界。
    func testCoverRefererPolicyOnInitialAndRedirectRequests() async throws {
        let page = URL(string: "https://user:pass@example.com/book?secret=value#fragment")!
        let delegate = AICoverRefererDelegate(page: page)
        XCTAssertEqual(
            delegate.request(URLRequest(url: URL(string: "https://example.com/image")!)).value(
                forHTTPHeaderField: "Referer"), "https://example.com/book?secret=value")
        for (target, expected) in [
            ("https://cdn.example/image", "https://example.com" as String?),
            ("http://example.com/image", nil),
        ] {
            var request = URLRequest(url: URL(string: target)!)
            request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
            let redirect = HTTPURLResponse(
                url: URL(string: "https://example.com/image")!, statusCode: 302, httpVersion: nil,
                headerFields: ["Location": target])!
            let session = URLSession(configuration: .ephemeral)
            let result: URLRequest? = await withCheckedContinuation { continuation in
                delegate.urlSession(
                    session, task: session.dataTask(with: URL(string: "https://example.com/image")!),
                    willPerformHTTPRedirection: redirect, newRequest: request
                ) { continuation.resume(returning: $0) }
            }
            session.invalidateAndCancel()
            XCTAssertEqual(result?.value(forHTTPHeaderField: "Referer"), expected)
        }
    }
}
