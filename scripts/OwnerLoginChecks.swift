import Foundation

@main
struct OwnerLoginChecks {
    static func main() {
        let root = "https://check.example.invalid"
        let entry = root + "/api/ios/guest/ready"
        let login = "https://vercel.com/sso-api"
        let callback = root + "/.well-known/vercel/test?return=1"
        let valid = URLRequest(url: URL(string: entry)!)
        let policy = OwnerLoginPolicy(entry: entry)

        func response(_ address: String, status: Int = 200, marker: String? = "43.3",
                      type: String = "text/plain; charset=utf-8") -> HTTPURLResponse {
            var fields = ["Content-Type": type]
            fields["X-Phrabit-Ready"] = marker
            return HTTPURLResponse(url: URL(string: address)!, statusCode: status,
                                   httpVersion: nil, headerFields: fields)!
        }

        precondition(policy.permits(valid, mainFrame: true, automatic: true) == .entry)
        precondition(policy.permits(valid, mainFrame: false, automatic: true) == .blocked)
        precondition(policy.accepts(response(entry), mainFrame: true))
        precondition(!policy.accepts(response(entry), mainFrame: false))
        for marker: String? in [nil, "", "42.1", "43.1", "43.2", "43.3, 43.2"] {
            precondition(!policy.accepts(response(entry, marker: marker), mainFrame: true))
        }
        for status in [204, 302, 401, 403, 404, 500] {
            precondition(!policy.accepts(response(entry, status: status), mainFrame: true))
        }
        precondition(!policy.accepts(response(entry, type: "text/html"), mainFrame: true))
        var direct = policy
        precondition(direct.decision(for: response(entry), mainFrame: true) == .connected)
        precondition(direct.decision(for: response(entry, status: 404), mainFrame: true) == .unavailable)
        precondition(direct.decision(for: response(entry, status: 401, type: "text/html"), mainFrame: true) == .showChallenge)
        precondition(direct.decision(for: response(entry, status: 403), mainFrame: true) == .rejected)
        precondition(direct.decision(for: response(entry), mainFrame: false) == .blocked)

        for address in [entry + "?return=1", entry + "#returned", entry + "/", entry + "/?return=1"] {
            let returned = URLRequest(url: URL(string: address)!)
            var flow = policy
            precondition(flow.decision(for: response(login), mainFrame: true) == .showLogin)
            precondition(flow.decision(for: response(callback), mainFrame: true) == .callback)
            precondition(flow.permits(returned, mainFrame: false, automatic: true) == .blocked)
            precondition(flow.permits(returned, mainFrame: true, automatic: false) == .blocked)
            precondition(flow.permits(returned, mainFrame: true, automatic: true) == .returnToEntry)
            precondition(!flow.verifying)
            precondition(!flow.accepts(response(address), mainFrame: true))
            var redirected = flow
            precondition(redirected.decision(for: response(entry), mainFrame: true) == .connected)
            precondition(!redirected.verifying)
            for status in [200, 404] {
                var check = flow
                precondition(check.decision(for: response(address, status: status), mainFrame: true) == .verify)
                precondition(check.verifying)
                precondition(check.permits(valid, mainFrame: true, automatic: true) == .entry)
                precondition(check.permits(returned, mainFrame: true, automatic: true) == .blocked)
                precondition(check.permits(URLRequest(url: URL(string: login)!), mainFrame: true, automatic: true) == .blocked)
                var repeated = check
                precondition(repeated.decision(for: response(address), mainFrame: true) == .loop)
                precondition(repeated.decision(for: response(login), mainFrame: true) == .loop)
                precondition(repeated.decision(for: response(entry, marker: nil), mainFrame: true) == .rejected)
                precondition(repeated.decision(for: response(entry, marker: "43.2"), mainFrame: true) == .rejected)
                precondition(check.decision(for: response(entry), mainFrame: true) == .connected)
            }
            for status in [302, 401, 403, 500] {
                precondition(flow.decision(for: response(address, status: status), mainFrame: true) == .rejected)
                precondition(!flow.verifying)
            }
            for request in [returned, valid] {
                var unsafe = request
                unsafe.httpMethod = "POST"
                precondition(flow.permits(unsafe, mainFrame: true, automatic: true) == .blocked)
                unsafe = request
                unsafe.httpBody = Data([1])
                precondition(flow.permits(unsafe, mainFrame: true, automatic: true) == .blocked)
                unsafe = request
                unsafe.httpBodyStream = InputStream(data: Data([1]))
                precondition(flow.permits(unsafe, mainFrame: true, automatic: true) == .blocked)
                for name in ["Authorization", "X-Vercel-Protection-Bypass", "X-Vercel-Set-Bypass-Cookie"] {
                    unsafe = request
                    unsafe.setValue("test", forHTTPHeaderField: name)
                    precondition(flow.permits(unsafe, mainFrame: true, automatic: true) == .blocked)
                }
            }
        }
        for page in [login, "https://www.vercel.com/login"] {
            precondition(policy.route(URL(string: page)) == .vercel)
            precondition(!policy.accepts(response(page), mainFrame: true))
        }
        precondition(policy.route(URL(string: callback)) == .callback)
        precondition(!policy.accepts(response(callback), mainFrame: true))
        precondition(policy.route(nil) == .blocked)
        for address in [root + "/", root + "/api/ios/guest/register", entry + "/bad", entry + "%3Freturn=1",
                        entry + "?x-vercel-protection-bypass=test", entry + "?%78-vercel-set-bypass-cookie=test",
                        entry + "?good=1&X_Vercel_Protection_Bypass=test", entry + "?%2578-vercel-admin=test",
                        "http://vercel.com/login", "https://vercel.com:443/login", "https://user@vercel.com/login",
                        "https://vercel.com.example.invalid/login", "https://example.invalid/.well-known/vercel/test",
                        root + "/.well-known/vercel/%2E%2E/register"] {
            precondition(policy.route(URL(string: address)) == .blocked)
            precondition(direct.decision(for: response(address), mainFrame: true) == .blocked)
        }
        print("Owner login: SSO handoff, canonical-only verification and loop rejection passed")
    }
}
