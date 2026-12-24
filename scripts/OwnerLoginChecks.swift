import Foundation

@main
struct OwnerLoginChecks {
    static func main() {
        let root = "https://check.example.invalid"
        let entry = root + "/api/ios/guest/ready"
        var policy = OwnerLoginPolicy(entry: entry)

        func response(_ address: String, status: Int = 200, marker: String? = "43.2") -> HTTPURLResponse {
            HTTPURLResponse(url: URL(string: address)!, statusCode: status, httpVersion: nil,
                            headerFields: marker.map { ["X-Phrabit-Ready": $0] })!
        }

        let valid = URLRequest(url: URL(string: entry)!)
        precondition(policy.permits(valid, mainFrame: true) == .entry)
        precondition(policy.permits(valid, mainFrame: false) == .blocked)
        precondition(policy.accepts(response(entry), mainFrame: true))
        precondition(!policy.accepts(response(entry), mainFrame: false))
        precondition(!policy.accepts(response(entry, marker: nil), mainFrame: true))
        precondition(!policy.accepts(response(entry, marker: "42.1"), mainFrame: true))
        precondition(!policy.accepts(response(entry, marker: "43.1"), mainFrame: true))
        for status in [204, 302, 401, 403, 404, 500] {
            precondition(!policy.accepts(response(entry, status: status), mainFrame: true))
        }
        for address in [entry + "?return=1", entry + "#returned", entry + "/"] {
            var request = URLRequest(url: URL(string: address)!)
            precondition(policy.permits(request, mainFrame: true) == .returnToEntry)
            precondition(!policy.accepts(response(address), mainFrame: true))
            request.httpMethod = "POST"
            precondition(policy.permits(request, mainFrame: true) == .blocked)
        }
        var withBody = valid
        withBody.httpBody = Data([1])
        precondition(policy.permits(withBody, mainFrame: true) == .blocked)
        precondition(policy.checkReturn())
        precondition(!policy.checkReturn())
        precondition(policy.accepts(response(entry), mainFrame: true))
        for login in ["https://vercel.com/sso-api", "https://www.vercel.com/login"] {
            precondition(policy.route(URL(string: login)) == .vercel)
            precondition(!policy.accepts(response(login), mainFrame: true))
        }
        let callback = root + "/.well-known/vercel/test?return=1"
        precondition(policy.route(URL(string: callback)) == .callback)
        precondition(!policy.accepts(response(callback), mainFrame: true))
        precondition(policy.route(nil) == .blocked)
        for address in [root + "/", root + "/api/ios/guest/register", entry + "/bad", entry + "%3Freturn=1",
                        "http://vercel.com/login", "https://vercel.com:443/login", "https://user@vercel.com/login",
                        "https://vercel.com.example.invalid/login", "https://example.invalid/.well-known/vercel/test",
                        root + "/.well-known/vercel/%2E%2E/register"] {
            precondition(policy.route(URL(string: address)) == .blocked)
            precondition(!policy.accepts(response(address), mainFrame: true))
        }
        print("Owner login route, single check and response checks passed")
    }
}
