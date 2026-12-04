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

@testable import MoonreadAI

final class AIRequestPrivacyBookAITests: BookAIValueFixture {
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
