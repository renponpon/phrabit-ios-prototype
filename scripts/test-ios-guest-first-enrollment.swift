import Foundation

@main
struct GuestEnrollmentEndpointTests {
    @MainActor
    static func main() {
        let origin = "https://phrabit-ios-enrollment-preview-123456789-renponpons-projects.vercel.app"
        let ticket = String(repeating: "ab", count: 32)
        guard let endpoint = GuestEnrollmentEndpoint(origin: origin, ticket: ticket) else {
            fatalError("The configured test origin must be accepted")
        }
        precondition(GuestAttestKeyScope.existingDeviceCheck.rawValue == "com.phrabit.app.guest-device-check.v1")
        precondition(GuestAttestKeyScope.existingDeviceCheck.rawValue != GuestAttestKeyScope.firstEnrollmentProbe.rawValue)
        for route: GuestCheckJSONAPI.Route in [.challenge, .register, .confirm] {
            let request = endpoint.request(for: route, body: Data())
            precondition(request.url?.absoluteString == origin + route.rawValue)
            precondition(request.httpMethod == "POST" && !request.httpShouldHandleCookies)
            precondition(request.value(forHTTPHeaderField: "X-Phrabit-Enrollment-Ticket") == ticket)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        for invalid in ["", "https://phrabit.com", origin + ".example.invalid", origin + "/anything",
                        origin + ":443", origin + "?query", origin + "#fragment",
                        origin.replacingOccurrences(of: "enrollment", with: "guest"),
                        origin.replacingOccurrences(of: "https:", with: "http:")] {
            precondition(GuestEnrollmentEndpoint(origin: invalid, ticket: ticket) == nil)
        }
        for invalid in ["", "123456", ticket + "\n"] {
            precondition(GuestEnrollmentEndpoint(origin: origin, ticket: invalid) == nil)
        }
    }
}
