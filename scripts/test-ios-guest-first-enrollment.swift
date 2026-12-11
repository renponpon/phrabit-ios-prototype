import Foundation

@main
struct GuestEnrollmentEndpointTests {
    @MainActor
    static func main() throws {
        let origin = "https://phrabit-ios-enrollment-preview-123456789-renponpons-projects.vercel.app"
        let ticket = "r1.1900000000." + String(repeating: "ab", count: 16) + "." + String(repeating: "cd", count: 32)
        guard let endpoint = GuestEnrollmentEndpoint(origin: origin, ticket: ticket) else {
            fatalError("The configured test origin must be accepted")
        }
        precondition(GuestAttestKeyScope.existingDeviceCheck.rawValue == "com.phrabit.app.guest-device-check.v1")
        precondition(GuestAttestKeyScope.existingDeviceCheck.rawValue != GuestAttestKeyScope.firstEnrollmentProbe.rawValue)
        for route: GuestCheckJSONAPI.Route in [.challenge, .confirm] {
            let request = try endpoint.request(for: route, body: Data())
            precondition(request.url?.absoluteString == origin + route.rawValue)
            precondition(request.httpMethod == "POST" && !request.httpShouldHandleCookies)
            precondition(request.value(forHTTPHeaderField: "X-Phrabit-Enrollment-Ticket") == ticket)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        precondition((try? endpoint.request(for: .register, body: Data())) == nil)
        for invalid in ["", "https://phrabit.com", origin + ".example.invalid", origin + "/anything",
                        origin + ":443", origin + "?query", origin + "#fragment",
                        origin.replacingOccurrences(of: "enrollment", with: "guest"),
                        origin.replacingOccurrences(of: "https:", with: "http:")] {
            precondition(GuestEnrollmentEndpoint(origin: invalid, ticket: ticket) == nil)
        }
        for invalid in ["", "123456", String(repeating: "ab", count: 32), ticket + "\n"] {
            precondition(GuestEnrollmentEndpoint(origin: origin, ticket: invalid) == nil)
        }
        let cases: [(Int, String, GuestEnrollmentCheckFailure)] = [
            (410, #"{"code":"window_expired"}"#, .expired),
            (410, #"{"code":"wrong"}"#, .unverified),
            (404, #"{"code":"not_found"}"#, .closed),
            (503, #"{"code":"unavailable"}"#, .unavailable),
        ]
        for (status, body, expected) in cases {
            do {
                _ = try GuestEnrollmentCheckFailure.checked(.init(status: status, body: Data(body.utf8)))
                fatalError("The reply must stop the verification")
            } catch {
                precondition(GuestEnrollmentCheckFailure.from(error) == expected)
            }
        }
        precondition(GuestEnrollmentCheckFailure.from(URLError(.notConnectedToInternet)) == .offline)
        precondition(GuestEnrollmentCheckFailure.from(URLError(.timedOut)) == .offline)
        precondition(GuestEnrollmentCheckFailure.from(URLError(.serverCertificateUntrusted)) == .unavailable)
        precondition(GuestEnrollmentCheckFailure.expired.message != GuestEnrollmentCheckFailure.offline.message)
        precondition(GuestAttestKeyScope.firstEnrollmentProbe.rawValue == "com.phrabit.app.guest-first-enrollment.v1")
    }
}
