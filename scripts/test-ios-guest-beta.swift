import Foundation

@main
@MainActor
struct GuestBetaTest {
    static func checkTabs() throws {
        precondition(GuestTabsConfiguration(settings: [:]) == nil)
        let settings = [
            "CFBundleVersion": "41.1",
            "PhrabitTabsOrigin": "https://phrabit-fixture-beta-web.vercel.app",
            "PhrabitGuestAPIOrigin": "https://phrabit-fixture-beta-voice.vercel.app",
            "PhrabitTabsAuthOrigin": "https://aaaaaaaaaaaaaaaaaaaa.supabase.co"
        ]
        guard let config = GuestTabsConfiguration(settings: settings) else { fatalError("fixture") }
        let key = GuestAttestKey(identifier: Data(repeating: 0xcd, count: 32).base64EncodedString(), phase: .registered)
        let marker = try config.betaConsentMarker(for: key)
        let otherKey = GuestAttestKey(identifier: Data(repeating: 0xab, count: 32).base64EncodedString(), phase: .registered)
        let otherMarker = try config.betaConsentMarker(for: otherKey)
        var previous = settings
        previous["CFBundleVersion"] = "40.1"
        let previousMarker = try GuestTabsConfiguration(settings: previous)?.betaConsentMarker(for: key)
        precondition(marker != Data(config.api.absoluteString.utf8) && marker != otherMarker)
        precondition(previousMarker != nil && marker != previousMarker)
        precondition(config.permits(config.web.appendingPathComponent("library")))
        precondition(!config.permits(config.api))
        precondition(!config.permits(URL(string: "https://tabs-fixture.vercel.app.other.invalid")))
        precondition(!config.permits(URL(string: "http://tabs-fixture.vercel.app")))
        var changed = settings
        changed["PhrabitGuestAPIOrigin"] = "https://phrabit-other-beta-voice.vercel.app"
        precondition(GuestTabsConfiguration(settings: changed) == nil)
        changed["PhrabitTabsOrigin"] = "https://phrabit-random-deployment.vercel.app"
        precondition(GuestTabsConfiguration(settings: changed) == nil)
        let login = "https://aaaaaaaaaaaaaaaaaaaa.supabase.co/auth/v1/authorize?provider=google&redirect_to=com.phrabit.app%3A%2F%2Fauth%2Fcallback&prompt=select_account&code_challenge_method=s256&code_challenge="
            + String(repeating: "a", count: 43) + "&skip_http_redirect=true"
        guard let url = config.loginURL(login) else { fatalError("PKCE") }
        precondition(!url.absoluteString.contains("skip_http_redirect"))
        precondition(config.loginURL(login + "&redirect_to=other") == nil)
        precondition(config.loginURL(login.replacingOccurrences(of: "s256", with: "plain")) == nil)
        precondition(config.loginURL(login.replacingOccurrences(of: "aaaaaaaaaaaaaaaaaaaa", with: "other")) == nil)
    }

    #if PHRABIT_STORE_CANDIDATE
    static func checkStoreBinding() throws {
        let pin = GuestTabsConfiguration.Release(web: "https://ios.example.invalid", api: "https://voice.example.invalid",
                                                 auth: "https://aaaaaaaaaaaaaaaaaaaa.supabase.co", build: "101.2", policy: "store-v1")
        let settings = [
            "CFBundleVersion": pin.build, "CFBundleIdentifier": "com.phrabit.app", "PhrabitStorePolicy": pin.policy,
            "PhrabitTabsOrigin": pin.web, "PhrabitGuestAPIOrigin": pin.api, "PhrabitTabsAuthOrigin": pin.auth
        ]
        precondition(GuestTabsConfiguration(settings: settings) == nil)
        guard let candidate = GuestTabsConfiguration(settings: settings, pinned: pin) else { fatalError("store fixture") }
        for field in settings.keys {
            var modified = settings
            modified[field] = settings[field]! + ".invalid"
            precondition(GuestTabsConfiguration(settings: modified, pinned: pin) == nil)
        }
        for path in ["/", "/add", "/drill", "/library", "/learning", "/data-safety"] {
            precondition(candidate.permits(URL(string: pin.web + path)))
        }
        for url in [pin.web + ".invalid", pin.web + "/?test=1", pin.web + "/api", pin.web + "/#test",
                    pin.web + "/%61dd", pin.api, pin.auth, "https://phrabit-fixture-beta-web.vercel.app"] {
            precondition(!candidate.permits(URL(string: url)))
        }
        precondition(GuestAttestKeyScope.storeDevice.rawValue != GuestAttestKeyScope.firstEnrollmentProbe.rawValue)
        precondition(GuestAttestKeyScope.storeDevice.rawValue != GuestAttestKeyScope.existingDeviceCheck.rawValue)
        let key = GuestAttestKey(identifier: Data(repeating: 0xcd, count: 32).base64EncodedString(), phase: .registered)
        let marker = try candidate.betaConsentMarker(for: key)
        precondition(marker.count == 32)
    }
    #endif

    static func main() async throws {
        #if PHRABIT_STORE_CANDIDATE
        try checkStoreBinding()
        #else
        try checkTabs()
        #endif
        #if PHRABIT_ACCOUNT_PILOT
        try await checkInvitations()
        #endif
        let store = MemoryKey()
        let provider = SyntheticAttest()
        let nonce = String(repeating: "ab", count: 32)
        let fingerprint = String(repeating: "cd", count: 32)
        let accountId = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let phraseBody = #"{"phraseId":"test-1","direction":"ja-to-zh","sourceText":"駅はどこですか？","targetText":"车站在哪里？","pinyin":"chēzhàn zài nǎlǐ"}"#
        let explanationChallenge = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        var checkingExplanation = false
        let now = Date(timeIntervalSince1970: 1_799_999_900)
        let expires = ISO8601DateFormatter().string(from: now.addingTimeInterval(60))
        let audio = Data([1, 2, 3])
        var allowed = true
        var exchanges = 0
        var loseKeyDuringConfirmation = false
        var uploads = 0
        var registrations = 0
        var confirmations = 0
        var revoke = false
        var challengeError: String?
        let client = GuestBetaTranslation(provider: provider, store: store, now: { now }, consent: { allowed }) { path, headers, body in
            exchanges += 1
            precondition(headers["X-Phrabit-Voice-Ticket"] == nil)
            switch path {
            case "/api/ios/guest/challenge":
                if let challengeError {
                    return .init(status: 429, body: Data(challengeError.utf8))
                }
                let payload = try JSONDecoder().decode([String: String].self, from: body)
                precondition(payload["keyHash"] == fingerprint)
                if revoke { allowed = false }
                let identifier = UUID().uuidString.lowercased()
                return .init(status: 200, body: Data("""
                    {"challengeId":"\(identifier)","nonce":"\(nonce)","expiresAt":"\(expires)"}
                    """.utf8))
            case "/api/ios/guest/register":
                registrations += 1
                return .init(status: 201, body: Data(#"{"status":"registered"}"#.utf8))
            case "/api/ios/guest/device-check":
                let payload = try JSONDecoder().decode([String: String].self, from: body)
                precondition(payload["keyHash"] == fingerprint && headers["Content-Type"] == "application/json")
                if payload["purpose"] == "device-check" {
                    precondition(payload.count == 2)
                    let identifier = checkingExplanation ? explanationChallenge : UUID().uuidString.lowercased()
                    if revoke { allowed = false }
                    return .init(status: 200, body: Data("""
                        {"challengeId":"\(identifier)","nonce":"\(nonce)","expiresAt":"\(expires)"}
                        """.utf8))
                }
                precondition(payload["proof"] != nil && payload["challengeId"] != nil)
                confirmations += 1
                if loseKeyDuringConfirmation { store.key = nil }
                return .init(status: 200, body: Data(#"{"status":"verified"}"#.utf8))
            case "/api/ios/guest/capture":
                uploads += 1
                precondition(body == audio && headers["X-Phrabit-Consent"] == "audio-consent-v1")
                precondition(headers["X-Phrabit-Key-Hash"] == fingerprint)
                let identifier = headers["X-Phrabit-Request-Id"]!
                return .init(status: 200, body: Data("""
                    {"requestId":"\(identifier)","mode":"live","sourceText":"駅","targetLanguage":"zh","targetText":"车站",
                     "readingType":"pinyin","reading":"chēzhàn","consumed":true,"remaining":2,"resetAt":"2027-01-01T00:00:00.000Z"}
                    """.utf8))
            default: throw GuestDeviceCheckError.unexpectedResponse
            }
        }
        do {
            _ = try await client.submitStoppedRecording(audio, milliseconds: 14800, target: .chinese, sessionID: UUID())
            fatalError("Auto-stop must never send")
        } catch GuestBetaTranslation.Failure.invalidRecording {}
        precondition(uploads == 0 && registrations == 0)
        for phase: GuestAttestKey.Phase? in [nil, .allocated, .awaitingConfirmation] {
            store.key = phase.map { GuestAttestKey(identifier: Data(repeating: 0xcd, count: 32).base64EncodedString(), phase: $0) }
            let original = store.key
            do {
                try await client.verifyExistingKey()
                preconditionFailure("Expected registered key only")
            } catch GuestDeviceCheckError.unsupportedKeyState {}
            do {
                _ = try await client.prepareWithoutAudio()
                preconditionFailure("Beta setup must not enroll or promote a key")
            } catch GuestDeviceCheckError.unsupportedKeyState {}
            do {
                _ = try await client.submitStoppedRecording(audio, milliseconds: 1000, target: .chinese, sessionID: UUID())
                preconditionFailure("Submission must not enroll or promote a key")
            } catch GuestDeviceCheckError.unsupportedKeyState {}
            do {
                _ = try await client.explanationProof(accountId: accountId, body: phraseBody)
                preconditionFailure("Explanation must not enroll a device")
            } catch GuestDeviceCheckError.unsupportedKeyState {}
            precondition(store.key == original && provider.created == 0 && exchanges == 0)
        }
        store.key = nil
        let registered = try await client.prepareWithoutAudio(allowEnrollment: true)
        precondition(registered.phase == .registered && registrations == 1 && confirmations == 1)
        let beforeSetup = exchanges
        let confirmed = try await client.prepareWithoutAudio()
        precondition(exchanges == beforeSetup + 2 && confirmed == registered && store.key == registered)
        precondition(uploads == 0 && registrations == 1 && confirmations == 2 && provider.created == 1)
        let beforeCancel = exchanges
        let cancelled = Task { @MainActor in
            try await client.submitStoppedRecording(audio, milliseconds: 1000, target: .chinese, sessionID: UUID())
        }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled recording must not request a challenge")
        } catch is CancellationError {}
        precondition(exchanges == beforeCancel)
        checkingExplanation = true
        for invalid in ["{}", #"{"audio":"AA=="}"#, String(repeating: "x", count: 24577)] {
            do {
                _ = try await client.explanationProof(accountId: accountId, body: invalid)
                preconditionFailure("Unexpected signing input")
            } catch GuestBetaTranslation.Failure.invalidReply {}
        }
        let proof = try await client.explanationProof(accountId: accountId, body: phraseBody)
        precondition(proof == ["challengeId": explanationChallenge, "keyHash": fingerprint, "assertion": "Ag=="])
        precondition(provider.lastDigest == "8d91c73109c2ee270dcc5148a38976717b252e4b9840a125a47c08431e843552")
        revoke = true
        provider.lastDigest = nil
        do {
            _ = try await client.explanationProof(accountId: accountId, body: phraseBody)
            preconditionFailure("Consent withdrawn while waiting for the challenge")
        } catch is CancellationError {}
        precondition(provider.lastDigest == nil && uploads == 0 && registrations == 1 && store.key == registered)
        checkingExplanation = false
        revoke = false
        allowed = true
        let result = try await client.submitStoppedRecording(audio, milliseconds: 14799, target: .chinese, sessionID: UUID())
        precondition(result.reading == "chēzhàn" && result.remaining == 2)
        let limited: [(String, GuestBetaTranslation.Failure)] = [
            (#"{"code":"daily_limited","resetAt":"2027-01-01T00:00:00.000Z"}"#, .daily(result.resetAt)),
            (#"{"code":"burst_limited","retryAt":"2027-01-01T00:00:00.000Z"}"#, .tooFrequent(result.resetAt)),
            (#"{"code":"budget_limited"}"#, .budget),
            (#"{"code":"duplicate"}"#, .duplicate),
            (#"{"code":"unverified"}"#, .device)
        ]
        for (body, expected) in limited {
            challengeError = body
            do {
                _ = try await client.submitStoppedRecording(audio, milliseconds: 1000, target: .english, sessionID: UUID())
                fatalError("Closed challenge must not send audio")
            } catch let failure as GuestBetaTranslation.Failure {
                precondition(failure == expected && !failure.message.isEmpty)
            }
        }
        challengeError = nil
        revoke = true
        do {
            _ = try await client.submitStoppedRecording(audio, milliseconds: 3000, target: .english, sessionID: UUID())
            fatalError("Must not upload after withdrawal")
        } catch is CancellationError {}
        precondition(uploads == 1 && registrations == 1 && provider.created == 1)
        revoke = false
        allowed = true
        provider.onAssertion = { store.key = nil }
        do {
            _ = try await client.submitStoppedRecording(audio, milliseconds: 1000, target: .chinese, sessionID: UUID())
            preconditionFailure("Key disappeared while signing")
        } catch GuestDeviceCheckError.unsupportedKeyState {}
        precondition(store.key == nil && uploads == 1)
        provider.onAssertion = nil
        store.key = registered
        loseKeyDuringConfirmation = true
        do {
            _ = try await client.prepareWithoutAudio()
            preconditionFailure("Setup must not succeed after key loss")
        } catch GuestDeviceCheckError.unsupportedKeyState {}
        precondition(store.key == nil && uploads == 1 && registrations == 1 && provider.created == 1)
    }

    #if PHRABIT_ACCOUNT_PILOT
    static func checkInvitations() async throws {
        let settings = [
            "CFBundleVersion": "99.1",
            "PhrabitTabsOrigin": "https://phrabit-invitefixture-beta-web.vercel.app",
            "PhrabitGuestAPIOrigin": "https://phrabit-invitefixture-beta-voice.vercel.app",
            "PhrabitTabsAuthOrigin": "https://aaaaaaaaaaaaaaaaaaaa.supabase.co"
        ]
        guard let config = GuestTabsConfiguration(settings: settings) else { fatalError("invitation config") }
        let nonce = String(repeating: "ab", count: 32)
        let link = config.web.absoluteString + "/join#" + nonce
        let installation = String(repeating: "ef", count: 32)
        let provider = SyntheticAttest()
        let store = MemoryKey()
        var calls: [String] = []
        var admitted = false
        var allowed = true
        var interrupt = false
        let transport: GuestInvitedDevice.Delivery = { url, headers, body in
            let path = url.lastPathComponent
            calls.append(path)
            precondition(url.absoluteString == config.api.absoluteString + "/api/ios/guest/" + path)
            precondition(headers["X-Phrabit-Installation"] == installation && headers["Content-Type"] == "application/json")
            let payload = try JSONDecoder().decode([String: String].self, from: body)
            if path == "admit" {
                precondition(headers.count == 3 && headers["X-Phrabit-Invitation"] == nonce && store.key == nil)
                precondition(payload == ["consent": "adults-jp-v1"] && provider.created == 0)
                if interrupt { allowed = false }
                return .init(status: admitted ? 200 : 404, body: Data(#"{"status":"admitted"}"#.utf8))
            }
            precondition(headers.count == 2 && admitted && allowed)
            precondition(payload["keyHash"] == String(repeating: "cd", count: 32))
            if path == "register" {
                precondition(payload["proof"] != nil)
                throw URLError(.networkConnectionLost)
            }
            if path == "device-check", payload["proof"] != nil {
                return .init(status: 200, body: Data(#"{"status":"verified"}"#.utf8))
            }
            precondition((path == "challenge" && payload["purpose"] == "register") ||
                         (path == "device-check" && payload["purpose"] == "device-check"))
            let expires = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
            let result = ["challengeId": UUID().uuidString.lowercased(), "nonce": nonce, "expiresAt": expires]
            return .init(status: 200, body: try JSONEncoder().encode(result))
        }
        func restart() -> GuestInvitedDevice {
            GuestInvitedDevice(configuration: config, provider: provider, store: store, deliver: transport)
        }
        let device = restart()
        let consent = { allowed }
        for invalid in ["https://other.invalid/join#" + nonce, link + "x", config.web.absoluteString + "/join?code=" + nonce] {
            do {
                try await device.verify(link: URL(string: invalid), consent: consent)
                preconditionFailure("Unexpected invitation")
            } catch GuestBetaTranslation.Failure.unavailable {}
        }
        precondition(calls.isEmpty)
        do {
            try await device.verify(link: URL(string: link), consent: consent)
            preconditionFailure("Closed registrations")
        } catch GuestBetaTranslation.Failure.unavailable {}
        admitted = true
        interrupt = true
        do {
            try await device.verify(link: URL(string: link), consent: consent)
            preconditionFailure("Consent withdrawn")
        } catch is CancellationError {}
        precondition(calls == ["admit", "admit"] && provider.created == 0 && store.key == nil)
        interrupt = false
        allowed = true
        do {
            try await device.verify(link: URL(string: link), consent: consent)
            preconditionFailure("Lost registration reply")
        } catch let error as URLError where error.code == .networkConnectionLost {}
        precondition(store.key?.phase == .awaitingConfirmation && provider.created == 1)
        let original = store.key?.identifier
        try await restart().verify(link: nil, consent: consent)
        try await restart().verify(link: nil, consent: consent)
        precondition(store.key?.phase == .registered && store.key?.identifier == original && provider.created == 1)
        precondition(calls == ["admit", "admit", "admit", "challenge", "register",
                                "device-check", "device-check", "device-check", "device-check"])
    }
    #endif
}

@MainActor
private final class MemoryKey: GuestAttestKeyStore {
    var key: GuestAttestKey?
    func read() throws -> GuestAttestKey? { key }
    func insert(_ new: GuestAttestKey) throws {
        precondition(key == nil)
        key = new
    }
    func replace(_ old: GuestAttestKey, with new: GuestAttestKey) throws {
        precondition(key == old && old.permitsUpdate(to: new))
        key = new
    }
}

#if PHRABIT_ACCOUNT_PILOT
extension MemoryKey: GuestInvitationStore {
    func installationClaim() throws -> String { String(repeating: "ef", count: 32) }
}
#endif

@MainActor
private final class SyntheticAttest: GuestAttestProvider {
    let isSupported = true
    var created = 0
    var onAssertion: (() -> Void)?
    var lastDigest: String?
    func generateKey() async throws -> String {
        created += 1
        return Data(repeating: 0xcd, count: 32).base64EncodedString()
    }
    func attestKey(_ identifier: String, clientDataHash: Data) async throws -> Data { Data([1]) }
    func generateAssertion(_ identifier: String, clientDataHash: Data) async throws -> Data {
        onAssertion?()
        lastDigest = clientDataHash.map { String(format: "%02x", $0) }.joined()
        return Data([2])
    }
}
