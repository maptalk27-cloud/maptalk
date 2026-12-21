import Foundation
import ImageIO
import XCTest

/// Runs against the ordinary local HTTP API with fresh accounts and isolated Keychain storage.
/// The caller supplies the existing simulator's real simulated location; no fixture launch path
/// or mock data is injected into the app.
final class BackendAccountUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func keepChatScreenshot(_ name: String, in app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    /// Same disposable local server as the notebook smoke suite. No test-only app screen.
    @MainActor
    func testWithdrawnLegacyBubbleOpensExistingMembersAndEditsOriginalInProfile() async throws {
#if DEBUG && targetEnvironment(simulator)
        let base = URL(string: "http://127.0.0.1:49687")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (bytes, response) = try? await session.data(from: base.appendingPathComponent("health")),
              response.url?.host == base.host, response.url?.port == base.port,
              let health = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              health["mode"] as? String == "local-development",
              (health["features"] as? [String: Any])?["legacyBubbleEditing"] as? Bool == true else {
            throw XCTSkip("Start backend/scripts/notebook-reader-smoke.mjs on loopback with legacy Bubble editing.")
        }
        let account = TestAccount(prefix: "ui_bubble")
        let registration = try await sendJSON(["handle":account.handle, "password":account.password],
            path:"v1/auth/register", token:nil, expectedStatus:201, baseURL:base, session:session)
        let token = try JSONDecoder().decode(Auth.self, from: registration).token
        let parent = UUID(), saved = UUID(), added = UUID()
        let originalTitle = "A long title for the original island album"
        try await createPrivateReel(id:saved, text:"Old island page", token:token, baseURL:base, session:session)
        _ = try await sendJSON(["id":added.uuidString, "kind":"poi", "visibility":"private",
            "location":["latitude":20.73,"longitude":-156.90], "place":["name":"Island café","category":"coffee"]],
            path:"v1/memories",token:token,expectedStatus:201,baseURL:base,session:session)
        let originalData = try await sendJSON(["id":parent.uuidString, "kind":"reel", "visibility":"public",
            "caption":"Island notebook", "location":["latitude":20.73, "longitude":-156.90],
            "cluster":["title":originalTitle, "memoryIds":[saved.uuidString]]],
            path:"v1/memories", token:token, expectedStatus:201, baseURL:base, session:session)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: originalData) as? [String:Any])
        func request(_ path: String, method: String, _ body: [String:Any]? = nil) async throws -> (Data, Int?) {
            var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval:5)
            req.httpMethod = method
            req.setValue("Bearer \(token)", forHTTPHeaderField:"Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField:"Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject:body)
            }
            let (data, reply) = try await session.data(for:req)
            return (data, (reply as? HTTPURLResponse)?.statusCode)
        }
        let path = "v1/memories/\(parent.uuidString)"
        let deleted = try await request("v1/memories/\(saved.uuidString)", method:"DELETE")
        XCTAssertEqual(deleted.1,204)
        let hidden = try await request(path+"/publication", method:"PATCH",
            ["visibility":"private","expectedRevision":try XCTUnwrap(original["editRevision"] as? Int)])
        XCTAssertEqual(hidden.1,200)
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend","--developer-login","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let handle = app.textFields["account.handle"], password = app.secureTextFields["account.password"]
        XCTAssertTrue(handle.waitForExistence(timeout:10)); handle.tap(); handle.typeText(account.handle)
        password.tap(); password.typeText(account.password+"\n")
        app.openPersonalPosts()
        app.revealPersonalPost(parent.uuidString).tap()
        let control = app.buttons["maptalk.editable-post.original-bubble"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 8) && control.isHittable)
        XCTAssertEqual(control.label, "Open original Bubble")
        XCTAssertEqual((control.value as? String)?.split(separator: " ").first, "1")
        // The sheet scales up during presentation; its accessibility frame
        // can still be interpolating after the button becomes hittable.
        let fullSize = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            control.frame.width >= 43.99 && control.frame.height >= 43.99
        }, object: nil)
        guard XCTWaiter.wait(for: [fullSize], timeout: 6) == .completed else {
            return XCTFail("The Bubble hit target did not settle to 44×44 points: \(control.frame).")
        }
        XCTAssertLessThanOrEqual(control.frame.width, 54, "One marker should not make room for the original title.")
        control.tap()
        let back = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@",
            "Back", ["map-journey-exit", "mymap.journey-header"])).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["@" + account.handle].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["published-bubble.member." + saved.uuidString].firstMatch.waitForExistence(timeout: 8),
                      "The withdrawn original must replay its surviving snapshot, even though the live source was deleted.")
        app.buttons["post-map.import"].tap()
        let picker = app.navigationBars["Import check-ins"]
        XCTAssertTrue(picker.waitForExistence(timeout:6))
        let frozenRow = app.staticTexts["Old island page"].firstMatch
        let addRow = app.buttons["inline-bubble.member."+added.uuidString]
        XCTAssertTrue(frozenRow.exists && !app.buttons["inline-bubble.member."+saved.uuidString].exists,
                      "The picker must seed the original snapshot, not discard it with its deleted source.")
        XCTAssertTrue(addRow.isHittable); addRow.tap()
        app.buttons["inline-bubble.confirm"].tap()
        back.tap()
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(8)
        repeat {
            let (data, status) = try await request(path, method:"GET")
            XCTAssertEqual(status,200)
            let row = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
            let cluster = try XCTUnwrap(row["cluster"] as? [String:Any])
            let ids = (cluster["members"] as? [[String:Any]])?.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) }
            if ids == [saved, added] {
                XCTAssertEqual(row["id"] as? String,parent.uuidString.lowercased())
                XCTAssertEqual(row["caption"] as? String,"Island notebook")
                XCTAssertEqual(row["publishedAt"] as? String,original["publishedAt"] as? String)
                XCTAssertEqual(row["visibility"] as? String,"private")
                XCTAssertEqual(cluster["title"] as? String,originalTitle)
                return
            }
            try await Task.sleep(for:.milliseconds(200))
        } while Date() < deadline
        XCTFail("Tapping the native Bubble editor did not persist the two ordered members on the private original.")
#else
        throw XCTSkip("Loopback acceptance is Debug simulator only.")
#endif
    }

#if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testPublishedFrozenBubbleStaysUntilBackRestoresSamePost() async throws {
        let base = URL(string: "http://127.0.0.1:49687")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (data, reply) = try? await session.data(from: base.appendingPathComponent("health")),
              reply.url?.host == base.host, reply.url?.port == base.port,
              (try? JSONSerialization.jsonObject(with: data) as? [String:Any])?["mode"] as? String == "local-development" else {
            throw XCTSkip("Run the isolated notebook fixture on loopback.")
        }
        let user = TestAccount(prefix: "ui_journey")
        let registration = try await sendJSON(["handle":user.handle, "password":user.password],
            path:"v1/auth/register", token:nil, expectedStatus:201, baseURL:base, session:session)
        let token = try JSONDecoder().decode(Auth.self, from: registration).token
        let parent = UUID(), member = UUID()
        try await createPrivateReel(id:member, text:"Exact frozen page", token:token, baseURL:base, session:session)
        _ = try await sendJSON(["id":parent.uuidString, "kind":"reel", "visibility":"public",
            "caption":"Old collection", "location":["latitude":20.73,"longitude":-156.90],
            "cluster":["title":"Island album","memoryIds":[member.uuidString]]],
            path:"v1/memories", token:token, expectedStatus:201, baseURL:base, session:session)
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend","--developer-login","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let login = app.textFields["account.handle"], password = app.secureTextFields["account.password"]
        XCTAssertTrue(login.waitForExistence(timeout: 10))
        login.tap(); login.typeText(user.handle); password.tap(); password.typeText(user.password + "\n")
        app.openPersonalPosts()
        app.revealPersonalPost(parent.uuidString).tap()
        let pill = app.buttons["post.bubble.legacy." + parent.uuidString].firstMatch
        XCTAssertTrue(pill.waitForExistence(timeout: 8) && pill.isHittable)
        let startY = pill.frame.midY
        pill.tap()
        let back = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier IN %@",
            "Back", ["map-journey-exit", "mymap.journey-header"])).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        // Pull from the replay sheet's handle, not the map behind it.
        let grabber = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Sheet Grabber")).firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 5))
        let start = grabber.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.50, dy: 0.98)),
                    withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(back.isHittable, "A down swipe in the one-member Bubble must not exit.")
        back.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 8) && pill.isHittable)
        XCTAssertFalse(back.exists)
        XCTAssertEqual(pill.frame.midY, startY, accuracy: 5, "Keep the original card detent.")

        let parentHandle = grabber.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        parentHandle.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.14)))
        let expanded = NSPredicate(format: "exists == true AND value == %@", "Expanded")
        let atTop = XCTNSPredicateExpectation(predicate: expanded, object: grabber)
        XCTAssertEqual(XCTWaiter.wait(for: [atTop], timeout: 5), .completed)
        let expandedY = grabber.frame.midY
        XCTAssertTrue(pill.isHittable)
        pill.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 8) && pill.isHittable)
        XCTAssertEqual(grabber.frame.midY, expandedY, accuracy: 5, "Back must not collapse the expanded parent.")
    }
#endif

    /// Start backend/scripts/notebook-reader-smoke.mjs on this Mac first. No real account.
    @MainActor
    func testOwnerOpensExactSamePinPostAndPrivateVideo() async throws {
#if DEBUG && targetEnvironment(simulator)
        let base = URL(string: "http://127.0.0.1:49687")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: base.appendingPathComponent("health")),
              response.url?.host == base.host, response.url?.port == base.port,
              let health = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              health["mode"] as? String == "local-development" else {
            throw XCTSkip("Start the isolated notebook-reader-smoke loopback fixture.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        app.launch()
        defer { app.terminate() }
        let handle = app.textFields["account.handle"], password = app.secureTextFields["account.password"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Local test · This Mac only")).firstMatch.exists)
        handle.tap(); handle.typeText("reader_smoke")
        password.tap(); password.typeText("onlyfordisposablesmoke\n")
        let me = app.tabBars.buttons["Me"]
        XCTAssertTrue(me.waitForExistence(timeout: 20)); me.tap()
        let posts = app.buttons["profile-c.tab.post"]
        XCTAssertTrue(posts.waitForExistence(timeout: 6)); posts.tap()
        for (suffix, title) in [(1, "Old shared photo"), (2, "Private movie"), (3, "Latest shared photo")] {
            let id = "ADFA4041-0000-4000-9000-" + String(format: "%012d", suffix)
            let row = app.revealPersonalPost(id)
            XCTAssertTrue(row.isHittable); row.tap()
            if suffix == 2 {
                let view = app.buttons["View video"].firstMatch
                XCTAssertTrue(view.waitForExistence(timeout: 10) && view.isHittable)
                let body = app.descendants(matching: .any)["maptalk.editable-post.caption"].firstMatch
                XCTAssertEqual(body.value as? String, title)
                view.tap()
                let close = app.buttons["Close video"].firstMatch
                XCTAssertTrue(close.waitForExistence(timeout: 10) && close.isHittable, "A real private video should play in this card")
                close.tap()
            } else {
                let caption = app.descendants(matching: .any)["experience.real.caption." + id].firstMatch
                XCTAssertTrue(caption.waitForExistence(timeout: 8))
                XCTAssertEqual(caption.label, title)
                XCTAssertTrue(app.frame.contains(CGPoint(x: caption.frame.midX, y: caption.frame.midY)),
                              "The tapped Post must be visible before any swipes, not just in the pager's cache.")
                XCTAssertFalse(app.textFields["maptalk.editable-post.title"].exists)
            }
            keepChatScreenshot(title, in: app)
            app.buttons["profile-a.focused-map.back"].tap()
            XCTAssertTrue(posts.waitForExistence(timeout: 5))
        }
#else
        throw XCTSkip("Loopback acceptance is Debug simulator only.")
#endif
    }

    @MainActor
    func testPeerHeartAndOwnerReadSameServerLike() async throws {
#if DEBUG && targetEnvironment(simulator)
        let base = URL(string: "http://127.0.0.1:49687")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (health, _) = try? await session.data(from: base.appendingPathComponent("health")),
              let json = try? JSONSerialization.jsonObject(with: health) as? [String:Any],
              json["mode"] as? String == "local-development" else {
            throw XCTSkip("Start the isolated notebook-reader-smoke loopback fixture.")
        }
        struct Login: Decodable { struct Account: Decodable { let id: UUID }; let token: String; let user: Account }
        func login(_ handle: String) async throws -> Login {
            let data = try await sendJSON(["handle":handle,"password":"onlyfordisposablesmoke"], path:"v1/auth/login",
                token:nil, expectedStatus:200, baseURL:base,session:session)
            return try JSONDecoder().decode(Login.self, from:data)
        }
        let owner = try await login("reader_smoke"), peer = try await login("reader_peer")
        func read(_ path: String, _ token: String) async throws -> [String:Any] {
            var req = URLRequest(url:base.appendingPathComponent(path))
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("Bearer " + token, forHTTPHeaderField:"Authorization")
            let (data,r) = try await session.data(for:req)
            XCTAssertEqual((r as? HTTPURLResponse)?.statusCode,200)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with:data) as? [String:Any])
        }
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend","--developer-login","-AppleLanguages","(en)","-AppleLocale","en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        app.launch(); defer { app.terminate() }
        let handle = app.textFields["account.handle"], pass = app.secureTextFields["account.password"]
        XCTAssertTrue(handle.waitForExistence(timeout:12))
        handle.tap(); handle.typeText("reader_peer"); pass.tap(); pass.typeText("onlyfordisposablesmoke\n")
        XCTAssertTrue(app.tabBars.buttons["Me"].waitForExistence(timeout:20))
        let arrow = app.buttons["maptalk.friend-pointer"].firstMatch
        if arrow.waitForExistence(timeout:5) && arrow.isHittable {
            arrow.tap()
        } else {
            let rail = app.descendants(matching:.any)["friend-story.author." + owner.user.id.uuidString].firstMatch
            XCTAssertTrue(rail.waitForExistence(timeout:8) && rail.isHittable); rail.tap()
            let profile = app.descendants(matching:.any)["friend-story.open-author"].firstMatch
            XCTAssertTrue(profile.waitForExistence(timeout:5) && profile.isHittable); profile.tap()
            let row = app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Latest shared photo")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout:7) && row.isHittable); row.tap()
        }
        let hearts = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "experience.real.toggle-like."))
        XCTAssertTrue(hearts.firstMatch.waitForExistence(timeout:10))
        let heart = try XCTUnwrap(hearts.allElementsBoundByIndex.first(where: { $0.isHittable }))
        let id = try XCTUnwrap(UUID(uuidString: String(heart.identifier.dropFirst("experience.real.toggle-like.".count))))
        let path = "v1/memories/" + id.uuidString
        for liked in [true,false] {
            heart.coordinate(withNormalizedOffset:.init(dx:0.5,dy:0.5)).tap()
            for _ in 0..<20 {
                let snapshot = try await read(path+"/like", peer.token)
                if (snapshot["liked"] as? Bool) == liked { break }
                try await Task.sleep(for:.milliseconds(125))
            }
            let mine = try await read(path+"/like", peer.token), theirs = try await read(path+"/like", owner.token)
            XCTAssertEqual(mine["liked"] as? Bool,liked); XCTAssertEqual(theirs["liked"] as? Bool,false)
            XCTAssertEqual(theirs["count"] as? Int,liked ? 1:0)
            let page = try await read(path+"/likes", owner.token)
            let likers = try XCTUnwrap(page["items"] as? [[String:Any]])
            XCTAssertEqual(likers.compactMap { ($0["handle"] as? String)?.lowercased() }, liked ? ["reader_peer"] : [])
            if liked {
                let count = app.buttons["experience.real.likes." + id.uuidString]
                XCTAssertTrue(count.isHittable); count.tap()
                XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS[c] %@", "reader_peer")).firstMatch.waitForExistence(timeout:6))
                app.buttons["Done"].tap()
            }
        }
#else
        throw XCTSkip("Loopback acceptance is Debug simulator only.")
#endif
    }

    @MainActor
    func testFriendsRequireConsentAndNeverSuggestOtherBetaMembers() async throws {
#if DEBUG && targetEnvironment(simulator)
        let base = try XCTUnwrap(URL(string: ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"]
            ?? "http://127.0.0.1:49675"))
        guard base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? ""),
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else {
            throw XCTSkip("Friends acceptance only uses a disposable loopback service.")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: base.appendingPathComponent("health")),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == base.host,
              response.url?.port == base.port,
              let health = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              health["mode"] as? String == "local-development",
              (health["features"] as? [String: Any])?["mutualFriends"] as? Bool == true else {
            throw XCTSkip("No disposable local-development server advertising mutualFriends.")
        }
        struct Registration: Decodable {
            struct Person: Decodable { let id: UUID }
            let user: Person
            let token: String
        }
        func create(_ account: TestAccount) async throws -> Registration {
            let data = try await sendJSON(["handle": account.handle, "password": account.password],
                path: "v1/auth/register", token: nil, expectedStatus: 201, baseURL: base, session: session)
            return try JSONDecoder().decode(Registration.self, from: data)
        }
        let alice = TestAccount(prefix: "fr_a"), bob = TestAccount(prefix: "fr_b"), stranger = TestAccount(prefix: "fr_z")
        let a = try await create(alice)
        let b = try await create(bob)
        let c = try await create(stranger)
        func ids(_ registration: Registration) async throws -> [String] {
            var request = URLRequest(url: base.appendingPathComponent("v1/friends"))
            request.setValue("Bearer \(registration.token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(page["items"] as? [[String: Any]]).compactMap { ($0["id"] as? String)?.lowercased() }
        }
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        defer { app.terminate() }
        func signInAndOpenFriends(_ account: TestAccount) throws {
            app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
            app.launch()
            let handle = app.textFields["account.handle"], password = app.secureTextFields["account.password"]
            guard handle.waitForExistence(timeout: 12) else { throw RegistrationFailure.formMissing }
            handle.tap(); handle.typeText(account.handle)
            password.tap(); password.typeText(account.password + "\n")
            let chats = app.tabBars.buttons["Chats"]
            guard chats.waitForExistence(timeout: 20) else { throw RegistrationFailure.registrationDidNotComplete }
            chats.tap()
            app.buttons["chats.friends"].tap()
            XCTAssertTrue(app.buttons["friends.add"].waitForExistence(timeout: 12))
        }
        try signInAndOpenFriends(alice)
        XCTAssertFalse(app.staticTexts["@\(bob.handle)"].exists)
        XCTAssertFalse(app.staticTexts["@\(stranger.handle)"].exists)
        let confirmedRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "friend.chat."))
        XCTAssertEqual(confirmedRows.count, 0)
        app.buttons["friends.add"].tap()
        let input = app.textFields["friends.address"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["friends.share-card"].exists, "Share your own invitation; do not suggest members.")
        keepChatScreenshot("Add Friends", in: app)
        input.tap(); input.typeText(bob.handle)
        XCTAssertFalse(app.staticTexts["@\(bob.handle)"].exists, "Typing a known handle must not confirm beta membership.")
        app.buttons["friends.send-request"].tap()
        XCTAssertTrue(app.staticTexts["If this person can receive a request, they’ll see it in Friends."].waitForExistence(timeout: 6))
        let aliceBefore = try await ids(a), bobBefore = try await ids(b)
        XCTAssertEqual(aliceBefore, []); XCTAssertEqual(bobBefore, [])
        app.terminate()
        try signInAndOpenFriends(bob)
        XCTAssertFalse(app.staticTexts["@\(stranger.handle)"].exists)
        let accept = app.buttons["Accept @\(alice.handle)"]
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        keepChatScreenshot("Friends - incoming request", in: app)
        accept.tap()
        let friendRow = app.buttons["friend.chat.\(a.user.id.uuidString.lowercased())"]
        XCTAssertTrue(friendRow.waitForExistence(timeout: 8))
        XCTAssertEqual(confirmedRows.count, 1)
        let aliceAfter = try await ids(a), bobAfter = try await ids(b), strangerAfter = try await ids(c)
        XCTAssertEqual(aliceAfter, [b.user.id.uuidString.lowercased()])
        XCTAssertEqual(bobAfter, [a.user.id.uuidString.lowercased()])
        XCTAssertEqual(strangerAfter, [])
        friendRow.tap()
        XCTAssertTrue(app.navigationBars["@\(alice.handle)"].waitForExistence(timeout: 8),
                      "Tapping a confirmed friend should open that person's conversation.")
#else
        throw XCTSkip("Local friends UI acceptance is simulator/Debug only.")
#endif
    }

    @MainActor
    func testChatLinkSendsRealTextReceivesReplyAndReturnsToInbox() async throws {
#if DEBUG && targetEnvironment(simulator)
        let configured = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"]
        let base = try XCTUnwrap(URL(string: configured ?? "http://127.0.0.1:49672"))
        guard base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? ""),
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/" else {
            throw XCTSkip("Chat acceptance requires a disposable loopback service.")
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        guard let (healthData, response) = try? await session.data(from: base.appendingPathComponent("health")),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == base.host,
              response.url?.port == base.port,
              let health = try? JSONSerialization.jsonObject(with: healthData) as? [String: Any],
              health["mode"] as? String == "local-development",
              (health["features"] as? [String: Any])?["directMessages"] as? Bool == true else {
            throw XCTSkip("No disposable MapFlick development chat server at the supplied test URL or dedicated port 49672.")
        }
        struct Registration: Decodable {
            struct Person: Decodable { let id: UUID }
            let user: Person
            let token: String
        }
        let sender = TestAccount(prefix: "ui_chat"), recipient = TestAccount(prefix: "ui_peer")
        func create(_ account: TestAccount) async throws -> Registration {
            let data = try await sendJSON(["handle": account.handle, "password": account.password],
                path: "v1/auth/register", token: nil, expectedStatus: 201, baseURL: base, session: session)
            return try JSONDecoder().decode(Registration.self, from: data)
        }
        let first = try await create(sender)
        let second = try await create(recipient)
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = base.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        defer { app.terminate() }
        // open(URL) launches a fresh process. Start with the link, so this
        // exercises the actual cold-start → sign-in → pending conversation path.
        app.open(try XCTUnwrap(URL(string: "mapflick://chat/\(second.user.id.uuidString.lowercased())")))
        let handle = app.textFields["account.handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.tap()
        handle.typeText(sender.handle)
        let password = app.secureTextFields["account.password"]
        password.tap()
        password.typeText(sender.password + "\n")
        let thread = app.navigationBars["@\(recipient.handle)"]
        // The conversation hides the tab bar; wait for the destination itself.
        guard thread.waitForExistence(timeout: 20) else {
            XCTFail("The link did not open the recipient's thread. Visible UI: \(app.debugDescription)")
            return
        }
        let input = app.descendants(matching: .any).matching(identifier: "chat.message-input").firstMatch
        let sent = "hello from the map", reply = "see you there"
        input.tap()
        input.typeText(sent)
        let send = app.buttons["chat.send"]
        waitUntilEnabled(send, timeout: 5, message: "Text-only messages do not need a POI.")
        send.tap()
        XCTAssertTrue(app.staticTexts[sent].waitForExistence(timeout: 10))

        let path = "v1/messages/\(first.user.id.uuidString.lowercased())"
        var get = URLRequest(url: base.appendingPathComponent(path))
        get.setValue("Bearer \(second.token)", forHTTPHeaderField: "Authorization")
        let (data, receipt) = try await session.data(for: get)
        XCTAssertEqual((receipt as? HTTPURLResponse)?.statusCode, 200)
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let items = try XCTUnwrap(page["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["text"] as? String }, [sent])
        _ = try await sendJSON(["id": UUID().uuidString, "text": reply], path: path, token: second.token,
                               expectedStatus: 201, baseURL: base, session: session)
        XCTAssertTrue(app.staticTexts[reply].waitForExistence(timeout: 24), "No pull-to-refresh in a foreground conversation.")
        keepChatScreenshot("Conversation - direct reply", in: app)
        thread.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Chats"].waitForExistence(timeout: 8))
        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", reply)).firstMatch
        let combinedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", reply)).firstMatch
        XCTAssertTrue(combinedRow.waitForExistence(timeout: 10) || row.exists || app.staticTexts[reply].exists)
        keepChatScreenshot("Chats - latest reply", in: app)
#else
        throw XCTSkip("Local chat acceptance is simulator/Debug only.")
#endif
    }

    @MainActor
    func testDemoEntersWithOneTapOfflineAndReturnsToSignIn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = "http://127.0.0.1:1"
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        defer { app.terminate() }
        app.launch()
        let mockEntry = app.buttons["account.demo"]
        XCTAssertTrue(mockEntry.waitForExistence(timeout: 10))
        XCTAssertEqual(mockEntry.label, "Use demo")
        let providers = ["apple", "google", "wechat"].map { app.buttons["account.\($0)"] }
        for button in providers {
            XCTAssertTrue(button.exists)
            XCTAssertEqual(button.frame.height, 54, accuracy: 1)
            XCTAssertEqual(button.frame.minX, providers[0].frame.minX, accuracy: 1)
            XCTAssertEqual(button.frame.width, providers[0].frame.width, accuracy: 1)
        }
        let landing = XCTAttachment(screenshot: app.screenshot())
        landing.name = "Unified login buttons and one-tap demo"
        landing.lifetime = .keepAlways
        add(landing)
        mockEntry.tap()
        XCTAssertTrue(app.tabBars.buttons["Me"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.textFields["account.mock.username"].exists)
        XCTAssertFalse(app.secureTextFields.firstMatch.exists)
        app.openPersonalProfile()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-b.row.visit:")).firstMatch
            .waitForExistence(timeout: 5), "The mock account should have the original demo memories, not an empty real account")
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let signOut = app.buttons["account.demo.signout"]
        for _ in 0..<4 where !signOut.isHittable { app.swipeUp() }
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        XCTAssertTrue(mockEntry.waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars.buttons["Me"].exists)
        // Re-entering never restores the deleted username/password sheet.
        mockEntry.tap()
        XCTAssertTrue(app.tabBars.buttons["Me"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testAppleLandingHasNoPasswordFormAndConfigurationFailureIsRetryable() throws {
        guard let address = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"] else {
            throw XCTSkip("Set MAPTALK_BACKEND_TEST_URL to an unconfigured local test server.")
        }
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = address
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.buttons["account.apple"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["account.google"].exists)
        XCTAssertTrue(app.buttons["account.wechat"].exists)
        XCTAssertTrue(app.buttons["account.demo"].exists)
        XCTAssertFalse(app.textFields["account.handle"].exists)
        XCTAssertFalse(app.secureTextFields["account.password"].exists)
        let error = app.staticTexts["Apple sign-in is not configured on this development server yet."]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        app.buttons["account.signin.retry"].tap()
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["Me"].exists, "A configuration failure must not enter a mock account")
    }

    @MainActor
    func testPublishedPOIFeedbackSurvivesTheRealAsyncSaveBridge() async throws {
#if DEBUG
        guard let value = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"] else {
            throw XCTSkip("Set MAPTALK_BACKEND_TEST_URL to a disposable localhost backend.")
        }
        let baseURL = try XCTUnwrap(URL(string: value))
        guard baseURL.scheme == "http", ["127.0.0.1", "localhost"].contains(baseURL.host ?? ""),
              baseURL.user == nil, baseURL.password == nil,
              baseURL.query == nil, baseURL.fragment == nil,
              baseURL.path.isEmpty || baseURL.path == "/" else {
            XCTFail("Feedback acceptance is restricted to a disposable localhost HTTP backend.")
            return
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (healthData, healthResponse) = try await session.data(from: baseURL.appendingPathComponent("health"))
        XCTAssertEqual((healthResponse as? HTTPURLResponse)?.statusCode, 200)
        let health = try XCTUnwrap(JSONSerialization.jsonObject(with: healthData) as? [String: Any])
        guard health["mode"] as? String == "local-development",
              (health["features"] as? [String: Any])?["poiFeedback"] as? Bool == true else {
            XCTFail("Use a local-development backend with POI feedback; never a beta or live server.")
            return
        }

        let account = TestAccount(prefix: "ui_feedback")
        let registration = try await sendJSON(["handle": account.handle, "password": account.password],
            path: "v1/auth/register", token: nil, expectedStatus: 201, baseURL: baseURL, session: session)
        let auth = try JSONDecoder().decode(Auth.self, from: registration)
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = baseURL.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        let alertMonitor = addUIInterruptionMonitor(withDescription: "Feedback test location permission") { alert in
            for title in ["Allow While Using App", "Allow While Using the App"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        defer {
            removeUIInterruptionMonitor(alertMonitor)
            app.terminate()
        }
        app.launch()
        let handle = app.textFields["account.handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.tap()
        handle.typeText(account.handle)
        let password = app.secureTextFields["account.password"]
        password.tap()
        password.typeText(account.password + "\n")

        let addPlace = app.buttons["Add a place"]
        XCTAssertTrue(addPlace.waitForExistence(timeout: 20))
        addPlace.tap()
        let choosePlace = app.buttons["maptalk.place.choose-landmark"]
        waitForAvatarControl(choosePlace)
        choosePlace.tap()
        let createPlace = app.buttons["maptalk.place.create-new"]
        XCTAssertTrue(createPlace.waitForExistence(timeout: 10))
        for _ in 0..<5 where !createPlace.isHittable {
            guard let scroll = app.scrollViews.allElementsBoundByIndex.first(where: { $0.isHittable }) else { break }
            scroll.swipeUp()
        }
        waitForAvatarControl(createPlace)
        createPlace.tap()
        let placeName = "Feedback regression \(UUID().uuidString.prefix(8))"
        let nameField = app.textFields["maptalk.place.new-name"]
        waitForAvatarControl(nameField)
        nameField.tap()
        nameField.typeText(placeName)
        app.buttons["Use this place"].tap()
        waitUntilGone(app.keyboards.firstMatch, timeout: 5, message: "The place editor should dismiss its keyboard")
        let publicAudience = app.buttons["maptalk.place.audience.public"]
        waitForAvatarControl(publicAudience)
        publicAudience.tap()
        let publish = app.buttons["maptalk.place.publish"]
        waitUntilEnabled(publish, timeout: 20,
                         message: "The existing simulator needs current simulated GPS to publish the visit")
        publish.tap()

        let save = app.buttons["maptalk.poi-feedback.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled, "Feedback is optional and starts empty")
        // Wait for the parent while the real overlay remains open, then prove
        // feedback changes neither its first publish time nor any other data.
        let original = try await waitForLocalFeedbackVisit(token: auth.token, baseURL: baseURL,
                                                          session: session, expectsFeedback: false)
        XCTAssertEqual(original["kind"] as? String, "poi")
        XCTAssertEqual(original["visibility"] as? String, "public")
        XCTAssertEqual((original["place"] as? [String: Any])?["name"] as? String, placeName)
        XCTAssertNotNil(original["createdAt"] as? String)
        XCTAssertNotNil(original["publishedAt"] as? String)
        XCTAssertNil(original["feedback"])

        let comment = "A quiet corner after lunch. I would come back with a friend."
        let commentField = app.descendants(matching: .any)["maptalk.poi-feedback.comment"].firstMatch
        waitForAvatarControl(commentField)
        commentField.tap()
        commentField.typeText("  " + comment + "  ")
        app.buttons["maptalk.poi-feedback.hype"].tap()
        XCTAssertTrue(app.buttons["maptalk.poi-feedback.hype"].isSelected)
        waitUntilEnabled(save, timeout: 5, message: "The optional feeling and comment should enable Save")
        save.tap()
        waitUntilGone(save, timeout: 10, message: "The saved feedback overlay must dismiss without a crash")
        XCTAssertEqual(app.state, .runningForeground, "A vanished overlay must not be mistaken for an app crash")
        XCTAssertTrue(addPlace.waitForExistence(timeout: 5))

        var updated = try await waitForLocalFeedbackVisit(token: auth.token, baseURL: baseURL,
                                                         session: session, expectsFeedback: true)
        let feedback = try XCTUnwrap(updated.removeValue(forKey: "feedback") as? [String: Any])
        XCTAssertEqual(feedback["endorsement"] as? String, "hype")
        XCTAssertEqual(feedback["comment"] as? String, comment)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject: updated, options: .sortedKeys),
                       try JSONSerialization.data(withJSONObject: original, options: .sortedKeys),
                       "Saving feedback must preserve the original ID, timestamps, location, visibility and content")
#else
        throw XCTSkip("Use Debug with -O and wholemodule for optimizer coverage; Release must never open developer login.")
#endif
    }

    @MainActor
    func testMyMapRowActionsPresentAndCancelWithoutChangingTheRecord() async throws {
        guard let value = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"] else {
            throw XCTSkip("Set MAPTALK_BACKEND_TEST_URL to a disposable localhost backend.")
        }
        let baseURL = try XCTUnwrap(URL(string: value))
        guard baseURL.scheme == "http", ["127.0.0.1", "localhost"].contains(baseURL.host ?? "") else {
            XCTFail("Row-action acceptance is restricted to a disposable localhost HTTP backend.")
            return
        }

        // Seed through the normal API, then use the ordinary sign-in and row
        // menu. No mock BackendStore, fixture route, GPS or media is required.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let account = TestAccount(prefix: "ui_row")
        let registration = try await sendJSON(["handle": account.handle, "password": account.password],
            path: "v1/auth/register", token: nil, expectedStatus: 201, baseURL: baseURL, session: session)
        let auth = try JSONDecoder().decode(Auth.self, from: registration)
        let recordID = UUID()
        let caption = "Row action acceptance \(UUID().uuidString.prefix(8))"
        let completed: [String: Any] = [
            "id": recordID.uuidString, "expectedRevision": NSNull(), "locationId": UUID().uuidString,
            "locationName": "Waterfront", "location": ["latitude": 37.3688, "longitude": -122.0363],
            "caption": caption, "capturedAt": ISO8601DateFormatter().string(from: .now),
            "mediaIds": [String](), "postCompleted": true
        ]
        _ = try await sendJSON(["mutationId": UUID().uuidString, "posts": [completed]],
            path: "v1/private-posts", method: "PUT", token: auth.token, expectedStatus: 200, baseURL: baseURL, session: session)

        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = baseURL.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        defer { app.terminate() }
        app.launch()
        let handle = app.textFields["account.handle"]
        XCTAssertTrue(handle.waitForExistence(timeout: 10))
        handle.tap()
        handle.typeText(account.handle)
        let password = app.secureTextFields["account.password"]
        password.tap()
        password.typeText(account.password)
        // The keyboard's Go action submits the existing form even when the
        // sign-in button is below the keyboard on the current simulator.
        password.typeText("\n")
        app.openPersonalPosts()

        let row = app.buttons["profile-b.row.post:" + recordID.uuidString]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.press(forDuration: 0.8)
        let edit = app.buttons["Edit caption"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let editor = app.textViews["post.caption.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "The on-demand row host must present the caption sheet")
        XCTAssertEqual(editor.value as? String, caption)
        app.buttons["Cancel"].firstMatch.tap()
        waitUntilGone(editor, timeout: 5, message: "Cancelling must remove the caption sheet and its row host")

        row.press(forDuration: 0.8)
        let delete = app.buttons["Delete post"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        let confirmation = app.staticTexts["Delete this post?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5), "A later row action must present a new confirmation host")
        if app.buttons["Cancel"].firstMatch.exists {
            app.buttons["Cancel"].firstMatch.tap()
        } else {
            // iOS 26 adapts confirmationDialog to a popover: cancellation is
            // the native outside-dismiss region rather than a Cancel row.
            let dismissRegion = app.otherElements["PopoverDismissRegion"]
            XCTAssertTrue(dismissRegion.exists)
            dismissRegion.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        waitUntilGone(confirmation, timeout: 5, message: "Cancelling must dismiss the delete confirmation")
        XCTAssertTrue(row.isHittable)

        var request = URLRequest(url: baseURL.appendingPathComponent("v1/memories/\(recordID.uuidString)"))
        request.setValue("Bearer \(auth.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(record["caption"] as? String, caption)
        XCTAssertEqual(record["visibility"] as? String, "private")
    }

    @MainActor
    func testRegisterPublishRestoreAndSwitchAccountsKeepsPrivateMemoriesPrivate() async throws {
        guard let value = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"] else {
            throw XCTSkip("Set MAPTALK_BACKEND_TEST_URL to run the real local backend UI flow.")
        }
        let baseURL = try XCTUnwrap(URL(string: value))
        guard baseURL.scheme == "http", ["127.0.0.1", "localhost"].contains(baseURL.host ?? "") else {
            XCTFail("The UI integration test requires a localhost HTTP backend.")
            return
        }

        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = baseURL.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        let alertMonitor = addUIInterruptionMonitor(withDescription: "Location permission") { alert in
            for title in ["Allow While Using App", "Allow While Using the App"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        defer {
            removeUIInterruptionMonitor(alertMonitor)
            app.terminate()
        }
        app.launch()
        let alice = TestAccount(prefix: "ui_alice")
        try register(alice, in: app)
        let share = app.buttons["maptalk.share-reel"]
        XCTAssertTrue(share.waitForExistence(timeout: 20), "Registration should enter the real map, not the mock account")

        let publicText = "Public walk \(UUID().uuidString.prefix(8))"
        share.tap()
        let text = app.textViews["maptalk.reel.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap()
        text.typeText(publicText)
        XCTAssertTrue(app.staticTexts["Current location"].waitForExistence(timeout: 15),
                      "The existing simulator needs a simulated GPS location before a live publish")
        // SwiftUI propagates the composer's container identifier onto its
        // header buttons; use the unique visible action, as a person does.
        let publish = app.buttons["Share"]
        waitUntilEnabled(publish, timeout: 15,
                         message: "Publishing requires location permission and a location on the existing simulator")
        publish.tap()
        let composer = app.descendants(matching: .any)["maptalk.publish-composer"].firstMatch
        waitUntilGone(composer, timeout: 20, message: "A durable local save should close the composer without waiting for upload")
        app.openPersonalPosts()
        XCTAssertTrue(app.buttons[publicText].waitForExistence(timeout: 10))

        // This is a normal authenticated server write, not a test-only app injection route.
        // It ensures the second account never receives the first account's private archive.
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let auth = try await authenticate(alice, baseURL: baseURL, session: session)
        // Composer dismissal now confirms local acceptance, not remote
        // publication. Wait for the ordinary API before cross-account checks.
        try await waitForServerPublication(text: publicText, token: auth.token, baseURL: baseURL, session: session)
        let privateText = "Private walk \(UUID().uuidString.prefix(8))"
        let privateID = UUID()
        try await createPrivateReel(id: privateID, text: privateText, token: auth.token,
                                    baseURL: baseURL, session: session)

        // Reusing the same app configuration preserves only this test's isolated saved session.
        app.terminate()
        app.launch()
        XCTAssertTrue(share.waitForExistence(timeout: 20), "Relaunch should restore the saved account")
        XCTAssertFalse(app.textFields["account.handle"].exists)
        app.openPersonalPosts()
        XCTAssertTrue(app.buttons[publicText].waitForExistence(timeout: 10))
        let privateRow = app.buttons["profile-b.row.post:\(privateID.uuidString)"]
        XCTAssertTrue(privateRow.waitForExistence(timeout: 10))
        XCTAssertEqual(privateRow.label, privateText)

        let audience = app.buttons["profile-b.audience"]
        audience.tap()
        XCTAssertTrue(app.staticTexts["@\(alice.handle)"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "profile-b.row.post:", publicText)).firstMatch.waitForExistence(timeout: 10),
                      "The profile should retain the publicly published Reel")
        XCTAssertFalse(privateRow.exists, "The friend preview must not contain private archive records")
        audience.tap()
        signOut(in: app)

        let bob = TestAccount(prefix: "ui_bob")
        try register(bob, in: app)
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        app.openPersonalPosts()
        XCTAssertTrue(app.staticTexts["No posts yet."].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons[publicText].exists)
        XCTAssertFalse(app.buttons[privateText].exists)
        XCTAssertFalse(privateRow.exists)

        openTab("MapFlick", in: app)
        let story = app.scrollViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", alice.handle)).firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 10), "The second account should see the first account's public feed story")
        story.tap()
        XCTAssertTrue(app.buttons[publicText].firstMatch.waitForExistence(timeout: 10),
                      "The shared text is part of the original tappable compact card")
        XCTAssertFalse(app.staticTexts[privateText].exists)

        // The compact accessibility group contains the author's separate
        // profile button. Expand with the sheet's ordinary grabber instead of
        // tapping the group's center, which can hit the author.
        let previewGrabber = app.buttons["Sheet Grabber"].firstMatch
        XCTAssertTrue(previewGrabber.waitForExistence(timeout: 5))
        previewGrabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.16)))
        let options = app.buttons["post.safety.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 10), "Safety actions belong on the original expanded card")
        XCTAssertTrue(options.isHittable)
        let expandedCard = XCTAttachment(screenshot: app.screenshot())
        expandedCard.name = "Original expanded card with report menu"
        expandedCard.lifetime = .keepAlways
        add(expandedCard)
        options.tap()
        let report = app.buttons["Report post"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let reason = app.buttons["Spam or misleading content"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        reason.tap()
        XCTAssertTrue(app.staticTexts["Report sent. The test organizer will review it."].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()

        // Remove this test's saved app session so later manual testing starts cleanly.
        let grabber = app.buttons["Sheet Grabber"].firstMatch
        if grabber.waitForExistence(timeout: 3) {
            grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
                forDuration: 0.1,
                thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.97))
            )
        }
        openTab("Me", in: app)
        app.buttons["Settings"].tap()
        let deleteAccount = app.buttons["account.delete"]
        for _ in 0..<4 where !deleteAccount.isHittable { app.swipeUp() }
        XCTAssertTrue(deleteAccount.waitForExistence(timeout: 5))
        deleteAccount.tap()
        let confirmDeletion = app.buttons["Delete account and posts"]
        XCTAssertTrue(confirmDeletion.waitForExistence(timeout: 5))
        confirmDeletion.tap()
        XCTAssertTrue(app.textFields["account.handle"].waitForExistence(timeout: 10),
                      "Deleting this disposable local test account must clear its saved session")
        _ = try await sendJSON(["handle": bob.handle, "password": bob.password],
            path: "v1/auth/login", token: nil, expectedStatus: 401, baseURL: baseURL, session: session)
    }

    /// Opt-in: seed a landscape photo in the existing Simulator's library and
    /// supply a disposable localhost server. This never accesses the live API.
    @MainActor
    func testAvatarCropCancelThenDragPinchAndSaveUploadsOnlyConfirmedSquare() async throws {
        guard let value = ProcessInfo.processInfo.environment["MAPTALK_BACKEND_TEST_URL"] else {
            throw XCTSkip("Set MAPTALK_BACKEND_TEST_URL and seed a Simulator photo to run avatar acceptance.")
        }
        let baseURL = try XCTUnwrap(URL(string: value))
        guard baseURL.scheme == "http", ["127.0.0.1", "localhost"].contains(baseURL.host ?? "") else {
            XCTFail("Avatar acceptance is restricted to a disposable localhost HTTP backend.")
            return
        }
        let app = XCUIApplication()
        app.launchArguments = ["--local-backend", "--developer-login",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["MAPTALK_BACKEND_URL"] = baseURL.absoluteString
        app.launchEnvironment["MAPTALK_ACCOUNT_TEST_NAMESPACE"] = UUID().uuidString
        let alertMonitor = addUIInterruptionMonitor(withDescription: "Avatar test location permission") { alert in
            for title in ["Allow While Using App", "Allow While Using the App"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        defer {
            removeUIInterruptionMonitor(alertMonitor)
            app.terminate()
        }
        app.launch()
        let account = TestAccount(prefix: "ui_avatar")
        try register(account, in: app)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let auth = try await authenticate(account, baseURL: baseURL, session: session)

        openTab("Me", in: app)
        let settings = app.buttons["profile.settings"]
        waitForAvatarControl(settings)
        settings.tap()
        let edit = app.buttons["profile.edit"]
        waitForAvatarControl(edit)
        edit.tap()
        let save = app.buttons["profile.edit.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "An unchanged profile must not become dirty just by opening it")

        try chooseAvatarPhoto(in: app)
        let cropCanvas = app.descendants(matching: .any)["profile.crop.canvas"].firstMatch
        waitForAvatarControl(cropCanvas)
        assertAvatarCropHeaderBelowStatusBar(in: app)
        attachAvatarScreenshot(app, name: "Avatar crop — full photo and circular framing")
        let cancelCrop = app.buttons["profile.crop.cancel"]
        waitForAvatarControl(cancelCrop)
        cancelCrop.tap()
        waitUntilGone(cancelCrop, timeout: 5, message: "Cancel should return to Edit Profile")
        XCTAssertTrue(save.exists)
        XCTAssertFalse(save.isEnabled, "Cancelling the first crop must leave the original avatar unchanged")
        let afterCancel = try await localAvatarProfile(token: auth.token, baseURL: baseURL, session: session)
        XCTAssertNil(afterCancel.user.avatar, "Opening and cancelling a crop must not update the server profile")

        // Re-selecting the same library asset must open a fresh crop session,
        // rather than being ignored because PhotosPicker retained its item.
        try chooseAvatarPhoto(in: app)
        waitForAvatarControl(cropCanvas)
        assertAvatarCropHeaderBelowStatusBar(in: app)
        cropCanvas.pinch(withScale: 1.7, velocity: 1.2)
        let start = cropCanvas.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.42))
        let end = cropCanvas.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.58))
        start.press(forDuration: 0.05, thenDragTo: end)
        attachAvatarScreenshot(app, name: "Avatar crop — dragged and zoomed before Use")
        let use = app.buttons["profile.crop.use"]
        waitUntilEnabled(use, timeout: 5, message: "A completed crop must be confirmable")
        use.tap()
        waitUntilGone(use, timeout: 10, message: "Use should return the confirmed crop to the edit draft")
        waitUntilEnabled(save, timeout: 5, message: "Confirming a crop should enable Save")
        attachAvatarScreenshot(app, name: "Avatar crop — confirmed draft before Save")
        let beforeSave = try await localAvatarProfile(token: auth.token, baseURL: baseURL, session: session)
        XCTAssertNil(beforeSave.user.avatar, "Use only confirms a local draft; Save owns the profile update")

        save.tap()
        waitUntilGone(save, timeout: 20, message: "Saving a cropped avatar must finish without hanging or crashing")
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        attachAvatarScreenshot(app, name: "Avatar crop — saved profile")
        let saved = try await localAvatarProfile(token: auth.token, baseURL: baseURL, session: session)
        XCTAssertEqual(saved.user.handle, account.handle)
        let avatar = try XCTUnwrap(saved.user.avatar)
        XCTAssertEqual(avatar.mimeType, "image/jpeg")
        XCTAssertTrue(avatar.path.hasPrefix("/v1/media/"))
        let mediaID = try XCTUnwrap(UUID(uuidString: avatar.id))
        // Construct from the verified local base and UUID, never a server-
        // supplied remote URL, so this integration test cannot leave localhost.
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/media/\(mediaID.uuidString.lowercased())"))
        request.setValue("Bearer \(auth.token)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? NSNumber).intValue
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? NSNumber).intValue
        XCTAssertEqual(width, height, "The actual authenticated avatar bytes must match the square crop")
        XCTAssertGreaterThan(width, 0)
        XCTAssertLessThanOrEqual(width, 1_024)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
    }

    @MainActor
    private func chooseAvatarPhoto(in app: XCUIApplication) throws {
        let choose = app.buttons["profile.edit.photo"]
        waitForAvatarControl(choose)
        choose.tap()
        // Observed iOS 26 PhotosPicker AX contract: assets are remote Images
        // with PXGGridLayout-Info and labels beginning "Photo," or "Video,".
        // Query the known asset directly; asking isHittable of every remote
        // image can hang even while the grid is visibly ready to receive taps.
        let photo = app.images.matching(NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@", "PXGGridLayout-Info", "Photo,"
        )).firstMatch
        guard photo.waitForExistence(timeout: 5) else {
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "Missing avatar photo — PhotosPicker accessibility tree"
            tree.lifetime = .keepAlways
            add(tree)
            throw NSError(domain: "MapTalkAvatarUITest", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No seeded Photo thumbnail in the native picker; inspect the attached tree."
            ])
        }
        let frame = photo.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        guard frame.width > 0, frame.height > 0, app.frame.contains(center) else {
            throw NSError(domain: "MapTalkAvatarUITest", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The native photo thumbnail does not have a visible on-screen frame."
            ])
        }
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: center.x, dy: center.y)).tap()
        XCTAssertTrue(app.buttons["profile.crop.use"].waitForExistence(timeout: 15),
                      "Selecting a library photo must open framing before changing the profile draft")
    }

    @MainActor
    private func assertAvatarCropHeaderBelowStatusBar(in app: XCUIApplication) {
        let bar = app.navigationBars["Adjust photo"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "The fullscreen crop needs its own safe-area-aware header")
        let cancel = app.buttons["profile.crop.cancel"]
        let use = app.buttons["profile.crop.use"]
        waitForAvatarControl(cancel)
        waitForAvatarControl(use)
        XCTAssertTrue(bar.frame.contains(CGPoint(x: cancel.frame.midX, y: cancel.frame.midY)))
        XCTAssertTrue(bar.frame.contains(CGPoint(x: use.frame.midX, y: use.frame.midY)))
        let statusBar = app.statusBars.firstMatch
        if statusBar.exists, statusBar.frame.height > 0 {
            XCTAssertGreaterThanOrEqual(cancel.frame.minY, statusBar.frame.maxY - 1,
                                        "Cancel must not overlap the status bar or Dynamic Island")
            XCTAssertGreaterThanOrEqual(use.frame.minY, statusBar.frame.maxY - 1,
                                        "Use must not overlap the status bar or Dynamic Island")
            let title = bar.staticTexts["Adjust photo"]
            XCTAssertGreaterThanOrEqual(title.frame.minY, statusBar.frame.maxY - 1,
                                        "The crop title must remain below system chrome")
        }
    }

    @MainActor
    private func waitForAvatarControl(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed,
                       "Expected visible avatar control: \(element.identifier)")
    }

    @MainActor
    private func attachAvatarScreenshot(_ app: XCUIApplication, name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private struct AvatarProfileResponse: Decodable {
        struct Profile: Decodable {
            struct Avatar: Decodable {
                let id: String
                let path: String
                let mimeType: String
            }
            let handle: String
            let avatar: Avatar?
        }
        let user: Profile
    }

    private func localAvatarProfile(token: String, baseURL: URL, session: URLSession) async throws -> AvatarProfileResponse {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/me"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(AvatarProfileResponse.self, from: data)
    }

    @MainActor
    private func register(_ account: TestAccount, in app: XCUIApplication) throws {
        let handle = app.textFields["account.handle"]
        guard handle.waitForExistence(timeout: 15) else { throw RegistrationFailure.formMissing }
        let mode = app.buttons["account.mode"]
        XCTAssertTrue(mode.exists)
        if mode.label.contains("New here") { mode.tap() }
        let submit = app.buttons["account.submit"]
        let registrationReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Create account"), object: submit)
        guard XCTWaiter.wait(for: [registrationReady], timeout: 5) == .completed else {
            throw RegistrationFailure.formMissing
        }
        handle.tap()
        handle.typeText(account.handle)
        XCTAssertEqual(handle.value as? String, account.handle)
        let password = app.secureTextFields["account.password"]
        XCTAssertTrue(password.exists)
        password.tap()
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
            throw RegistrationFailure.keyboardMissing
        }
        // SwiftUI's .newPassword field can replace its underlying secure input when it first
        // acquires focus. Resolve the field for each keystroke instead of sending one bulk
        // synthesized event immediately after tapping it. Only random test credentials are used.
        for character in account.password {
            app.secureTextFields["account.password"].typeText(String(character))
        }
        let completePassword = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value.length == %d", account.password.count), object: password)
        guard XCTWaiter.wait(for: [completePassword], timeout: 5) == .completed else {
            // Report the count only, never the secure value or generated password. Do not send
            // a request with incomplete input and mistake its validation error for a server bug.
            let enteredCount = (password.value as? String)?.count ?? 0
            throw RegistrationFailure.incompletePassword(expected: account.password.count, observed: enteredCount)
        }
        if submit.isHittable {
            XCTAssertTrue(submit.isEnabled)
            submit.tap()
        } else {
            // The secure field's standard Go action submits the same form when its button is
            // below the keyboard on a smaller device.
            password.typeText("\n")
        }
        guard app.buttons["maptalk.share-reel"].waitForExistence(timeout: 20) else {
            throw RegistrationFailure.registrationDidNotComplete
        }
    }

    @MainActor
    private func openTab(_ title: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 8))
        tab.tap()
    }

    @MainActor
    private func signOut(in app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let signOut = app.buttons["account.signout"]
        for _ in 0..<4 where !signOut.isHittable { app.swipeUp() }
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        XCTAssertTrue(signOut.isHittable)
        signOut.tap()
        XCTAssertTrue(app.textFields["account.handle"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func waitUntilEnabled(_ element: XCUIElement, timeout: TimeInterval, message: String) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, message)
    }

    @MainActor
    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval, message: String) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: timeout), .completed, message)
    }

    private struct TestAccount {
        let handle: String
        // 24 random ASCII characters satisfy the real server rules without changing keyboard
        // layouts mid-input. Production password validation remains untouched.
        let password = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24))
        init(prefix: String) {
            handle = "\(prefix)_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16))"
        }
    }

    private enum RegistrationFailure: LocalizedError {
        case formMissing
        case keyboardMissing
        case incompletePassword(expected: Int, observed: Int)
        case registrationDidNotComplete

        var errorDescription: String? {
            switch self {
            case .formMissing: return "The registration form did not become ready."
            case .keyboardMissing: return "The password field did not acquire its software keyboard."
            case let .incompletePassword(expected, observed):
                return "Secure input was incomplete before submission: expected \(expected) characters, observed \(observed) masked characters."
            case .registrationDidNotComplete: return "Registration did not enter the app; the test stopped before attempting to publish."
            }
        }
    }

    private struct Auth: Decodable { let token: String }

    private func authenticate(_ account: TestAccount, baseURL: URL, session: URLSession) async throws -> Auth {
        let data = try await sendJSON(["handle": account.handle, "password": account.password],
            path: "v1/auth/login", token: nil, expectedStatus: 200, baseURL: baseURL, session: session)
        return try JSONDecoder().decode(Auth.self, from: data)
    }

    private func waitForLocalFeedbackVisit(token: String, baseURL: URL, session: URLSession,
                                          expectsFeedback: Bool) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            var request = URLRequest(url: baseURL.appendingPathComponent("v1/me/memories"), timeoutInterval: 5)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let items = try XCTUnwrap(page["items"] as? [[String: Any]])
            if let visit = items.first {
                XCTAssertEqual(items.count, 1, "Feedback must update this account's one visit, not publish another")
                if (visit["feedback"] != nil) == expectsFeedback { return visit }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw NSError(domain: "MapTalkFeedbackUITest", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "The ordinary local API did not receive the \(expectsFeedback ? "feedback update" : "parent visit")."])
    }

    private func createPrivateReel(id: UUID, text: String, token: String, baseURL: URL, session: URLSession) async throws {
        _ = try await sendJSON([
            "id": id.uuidString, "kind": "reel", "visibility": "private", "caption": text,
            "location": ["latitude": 37.3688, "longitude": -122.0363]
        ], path: "v1/memories", token: token, expectedStatus: 201, baseURL: baseURL, session: session)
    }

    private func waitForServerPublication(text: String, token: String, baseURL: URL, session: URLSession) async throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            var request = URLRequest(url: baseURL.appendingPathComponent("v1/me/memories"), timeoutInterval: 5)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let page = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let items = page?["items"] as? [[String: Any]] ?? []
            if items.contains(where: { $0["caption"] as? String == text && $0["visibility"] as? String == "public" }) { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("The locally accepted Reel did not reach the backend before cross-account verification")
    }

    private func sendJSON(_ body: [String: Any], path: String, method: String = "POST", token: String?, expectedStatus: Int,
                          baseURL: URL, session: URLSession) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, expectedStatus)
        return data
    }
}
