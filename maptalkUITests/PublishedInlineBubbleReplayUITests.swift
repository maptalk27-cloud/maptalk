import Foundation
import UIKit
import XCTest

#if DEBUG && targetEnvironment(simulator)
final class PublishedInlineBubbleReplayUITests: XCTestCase {
    @MainActor
    func testAlreadyPublishedInlineBubbleOpensMapAndReturnsToOriginalCompactPost() async throws {
        try await exerciseReplay(.publishedPost)
    }

    @MainActor
    func testPrivateMixedProfileMapReplaysBubbleAndReturnsToSelectedMapPin() async throws {
        try await exerciseReplay(.privateMap)
    }

    @MainActor
    func testWithdrawnOriginalBubbleFromMixedMapReplaysAndReturnsToSelectedMapPin() async throws {
        try await exerciseReplay(.withdrawnOriginalMap)
    }

    @MainActor
    func testOwnerPrivatePostUsesClassicLayoutWithoutPreviewFlag() async throws {
        try await exerciseReplay(.privateList)
    }

    private enum Entry { case publishedPost, privateMap, withdrawnOriginalMap, privateList }

    @MainActor
    private func exerciseReplay(_ entry: Entry) async throws {
        continueAfterFailure = false
        let base = URL(string: "http://127.0.0.1:49687")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (bytes, healthReply) = try? await session.data(from: base.appendingPathComponent("health")),
              healthReply.url?.host == base.host, healthReply.url?.port == base.port,
              let health = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              health["mode"] as? String == "local-development",
              (health["features"] as? [String: Any])?["inlinePostBubbles"] as? Bool == true else {
            throw XCTSkip("Start the disposable notebook-reader-smoke backend on 127.0.0.1:49687.")
        }
        func send(_ method: String, _ path: String, _ body: [String: Any], _ status: Int,
                  token: String? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 8)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, reply) = try await session.data(for: request)
            XCTAssertEqual((reply as? HTTPURLResponse)?.statusCode, status, "Unexpected response to " + method + " " + path)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let handle = "uib_" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))
        let password = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
        let auth = try await send("POST", "v1/auth/register", ["handle": handle, "password": password], 201)
        let token = try XCTUnwrap(auth["token"] as? String)
        let tile = CGRect(x: 0, y: 0, width: 24, height: 24)
        func uploadPhoto(_ color: UIColor) async throws -> String {
            let photo = UIGraphicsImageRenderer(bounds: tile).pngData { context in
                color.setFill()
                context.fill(tile)
            }
            var upload = URLRequest(url: base.appendingPathComponent("v1/media"), timeoutInterval: 8)
            upload.httpMethod = "POST"
            upload.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            upload.setValue("image/png", forHTTPHeaderField: "Content-Type")
            upload.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
            upload.httpBody = photo
            let (asset, assetReply) = try await session.data(for: upload)
            XCTAssertEqual((assetReply as? HTTPURLResponse)?.statusCode, 201)
            return try XCTUnwrap((JSONSerialization.jsonObject(with: asset) as? [String: Any])?["id"] as? String)
        }
        let mediaID = try await uploadPhoto(.systemTeal)
        let first = UUID(), second = UUID(), parent = UUID()
        let location = ["latitude": 47.620, "longitude": -122.350]
        for (id, name, point) in [(first, "First coffee", location),
                                  (second, "Second coffee", ["latitude": 47.622, "longitude": -122.352])] {
            _ = try await send("POST", "v1/memories", ["id": id.uuidString, "kind": "poi", "visibility": "public",
                "location": point, "mediaIds": id == second ? [mediaID] : [],
                "place": ["name": name, "category": "coffee"]], 201, token: token)
        }
        // A real textless, medialess, bubble-only draft: the reader must not need
        // a title, a text hit target, or a successful video playback to draw the pill.
        // Separate it from both POIs so the native map can expose the Post pin directly.
        let parentPoint = ["latitude": 47.648, "longitude": -122.387]
        var draft: [String: Any] = ["id": parent.uuidString, "expectedRevision": NSNull(), "location": parentPoint,
            "locationId": UUID().uuidString, "caption": "", "mediaIds": [String](), "locationName": "Weekend",
            "capturedAt": ISO8601DateFormatter().string(from: Date()),
            "inlineBubbles": [["offset": 0, "memberIds": [first.uuidString, second.uuidString]]]]
        if entry == .privateList {
            draft["title"] = "Coffee walk"
            draft["caption"] = "Two stops before work."
            let firstPhoto = try await uploadPhoto(.systemOrange)
            let secondPhoto = try await uploadPhoto(.systemPurple)
            draft["mediaIds"] = [firstPhoto, secondPhoto]
        }
        if entry == .withdrawnOriginalMap {
            let original = try await send("POST", "v1/memories", ["id": parent.uuidString,
                "kind": "reel", "visibility": "public", "caption": "Weekend", "location": parentPoint,
                "cluster": ["title": "Weekend bubble", "memoryIds": [first.uuidString, second.uuidString]]], 201, token: token)
            let revision = try XCTUnwrap(original["editRevision"] as? Int)
            _ = try await send("PATCH", "v1/memories/" + parent.uuidString + "/publication",
                ["expectedRevision": revision, "visibility": "private"], 200, token: token)
        } else {
            let saved = try await send("PUT", "v1/private-posts",
                ["mutationId": UUID().uuidString, "posts": [draft]], 200, token: token)
            if entry == .publishedPost {
                let revision = try XCTUnwrap((saved["posts"] as? [[String: Any]])?.first?["editRevision"] as? Int)
                _ = try await send("PATCH", "v1/memories/" + parent.uuidString + "/publication",
                                  ["expectedRevision": revision, "visibility": "public"], 200, token: token)
            }
        }

        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let login = app.textFields["account.handle"], secret = app.secureTextFields["account.password"]
        XCTAssertTrue(login.waitForExistence(timeout: 10)); login.tap(); login.typeText(handle)
        secret.tap(); secret.typeText(password + "\n")
        let pillID: String
        switch entry {
        case .privateList:
            app.openPersonalPosts()
            app.revealPersonalPost(parent.uuidString).tap()
            try assertClassicOwnerLayout(in: app)
            return
        case .publishedPost:
            app.openPersonalPosts()
            app.revealPersonalPost(parent.uuidString).tap()
            pillID = "post.bubble.replay." + parent.uuidString + ".0"
        case .privateMap, .withdrawnOriginalMap:
            app.openPersonalMap()
            let pin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-a.pin.post:")).firstMatch
            XCTAssertTrue(pin.waitForExistence(timeout: 10) && pin.isHittable, "The owner sees the private Post as an actual pin.")
            pin.tap()
            pillID = entry == .privateMap ? "maptalk.editable-post.read-bubble" : "maptalk.editable-post.original-bubble"
        }
        let pill = app.buttons[pillID].firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 10) && pill.isHittable, "The initially compact Post must have its own Bubble.")
        if entry == .publishedPost {
            // SwiftUI exposes the outer notebook card, not its nested originalPost wrapper.
            let card = app.otherElements.matching(identifier: "maptalk.editable-post.card")
                .containing(.button, identifier: pillID).firstMatch
            let author = app.descendants(matching: .any)["experience.real.author." + parent.uuidString].firstMatch
            let timestamp = app.descendants(matching: .any)["experience.real.timestamp." + parent.uuidString].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 5) && author.exists && timestamp.exists)
            let positioned = NSPredicate { _, _ in
                pill.frame.midX < card.frame.midX && abs(author.frame.midY - timestamp.frame.midY) <= 6
            }
            let settled = XCTNSPredicateExpectation(predicate: positioned, object: nil)
            await fulfillment(of: [settled], timeout: 4)
        }
        pill.tap()
        let back = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@",
            "Back", ["map-journey-exit", "mymap.journey-header"])).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["published-bubble.member." + first.uuidString]
            .firstMatch.waitForExistence(timeout: 8),
                      "Replay the actual first authored visit on the map.")
        XCTAssertTrue(app.staticTexts["@\(handle)"].firstMatch.exists)
        XCTAssertFalse(app.scrollViews.buttons.matching(NSPredicate(format: "label == %@", "Second coffee")).firstMatch.exists)
        app.descendants(matching: .any)["published-bubble.member." + first.uuidString].firstMatch.swipeLeft()
        XCTAssertTrue(app.descendants(matching: .any)["published-bubble.member." + second.uuidString]
            .firstMatch.waitForExistence(timeout: 6),
                      "Choosing the next visit updates the map card inside the same Bubble.")
        // The heading can change before the actual selected media arrives.
        // The fixture is a solid teal photograph; sample the card, not the map.
        let mediaDeadline = Date().addingTimeInterval(8)
        var sawPhoto = false
        repeat {
            let shot = app.screenshot()
            if Self.containsFixturePhoto(shot.image) {
                let evidence = XCTAttachment(screenshot: shot)
                evidence.name = "Selected second visit photo on the replay map"
                evidence.lifetime = .keepAlways
                add(evidence)
                sawPhoto = true
                break
            }
            try await Task.sleep(for: .milliseconds(200))
        } while Date() < mediaDeadline
        XCTAssertTrue(sawPhoto, "The second visit must show its own photo, not just its place heading.")
        let firstCard = app.descendants(matching: .any)["published-bubble.member." + first.uuidString].firstMatch
        let lastCard = app.descendants(matching: .any)["published-bubble.member." + second.uuidString].firstMatch
        lastCard.swipeLeft()
        XCTAssertTrue(firstCard.waitForExistence(timeout: 5), "Continue forward from last to first.")
        firstCard.swipeRight()
        XCTAssertTrue(lastCard.waitForExistence(timeout: 5), "Continue backward from first to last.")
        lastCard.swipeDown()
        XCTAssertTrue(lastCard.waitForNonExistence(timeout: 5), "The compact card should be gone.")
        XCTAssertTrue(back.isHittable, "The Bubble map must stay open without a card.")
        app.buttons["Second coffee"].firstMatch.tap()
        XCTAssertTrue(lastCard.waitForExistence(timeout: 5), "The map pin reopens the same visit.")
        back.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 8) && pill.isHittable)
        XCTAssertFalse(back.exists)
    }

    @MainActor
    private func assertClassicOwnerLayout(in app: XCUIApplication) throws {
        func control(_ suffix: String) -> XCUIElement {
            app.buttons["maptalk.editable-post." + suffix].firstMatch
        }
        func check(bubble: XCUIElement) throws -> CGFloat {
            XCTAssertTrue(bubble.waitForExistence(timeout: 8) && bubble.isHittable)
            XCTAssertTrue(bubble.label.contains("2 memories"))
            let tiles = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'post-matrix.gallery.photo.'"))
            XCTAssertTrue(tiles.firstMatch.waitForExistence(timeout: 5))
            let frames = tiles.allElementsBoundByIndex.map(\.frame)
            XCTAssertEqual(frames.count, 2)
            let media = try XCTUnwrap(frames.reduce(nil as CGRect?) { $0?.union($1) ?? $1 })
            let pill = bubble.frame
            XCTAssertEqual(pill.minX, media.minX, accuracy: 3)
            XCTAssertGreaterThanOrEqual(pill.minY - media.maxY, -1)
            XCTAssertLessThanOrEqual(pill.minY - media.maxY, 24)
            return pill.minX
        }
        let read = control("read-bubble")
        XCTAssertTrue(read.waitForExistence(timeout: 8))
        let readX = read.frame.minX
        app.buttons["Post options"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label == 'Edit' AND identifier != 'profile-c.map.edit'")).firstMatch.tap()
        let editX = try check(bubble: read)
        XCTAssertEqual(editX, readX, accuracy: 3)
        XCTAssertEqual(app.textFields["maptalk.editable-post.title"].firstMatch.value as? String, "Coffee walk")
        app.buttons["Save changes"].firstMatch.tap()
        XCTAssertTrue(read.waitForExistence(timeout: 5) && read.isHittable)
        XCTAssertTrue(read.label.contains("2 memories"))
    }

    private static func containsFixturePhoto(_ image: UIImage) -> Bool {
        guard let source = image.cgImage else { return false }
        let region = CGRect(x: CGFloat(source.width) * 0.25, y: CGFloat(source.height) * 0.70,
                            width: CGFloat(source.width) * 0.5, height: CGFloat(source.height) * 0.16)
        guard let crop = source.cropping(to: region) else { return false }
        var rgba = [UInt8](repeating: 0, count: 16 * 16 * 4)
        return rgba.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            let p = buffer.bindMemory(to: UInt8.self)
            return stride(from: 0, to: p.count, by: 4).filter { i in
                let r = Int(p[i]), g = Int(p[i+1]), b = Int(p[i+2])
                return g > r + 45 && b > r + 55 && b >= g - 10
            }.count > 64
        }
    }
}
#endif
