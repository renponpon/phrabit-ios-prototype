import WebKit

@MainActor
enum CandidateLesson {
    static func issue(web: WKWebView, page: URL, path: String,
                      headers: [String: String], body: Data) async throws -> GuestCheckJSONAPI.Reply {
        guard path == "/api/ios/guest/device-check",
              headers == ["Content-Type": "application/json"], body.count <= 200,
              let encoded = String(data: body, encoding: .utf8),
              let root = StudyRoute.root(.main), let host = root.host,
              web.url == page, !web.isLoading, StudyRoute.permits(page, root: root, login: false)
        else { throw CancellationError() }
        let script = """
        if (location.origin !== expected || document.visibilityState !== "visible" ||
            document.documentElement.dataset.phrabitStudy !== "27.1") throw Error("unavailable");
        const response = await fetch("/api/ios/guest/device-check", {
          method:"POST", body:encoded, credentials:"same-origin", mode:"same-origin",
          cache:"no-store", redirect:"error", signal:AbortSignal.timeout(10000),
          headers:{"Content-Type":"application/json","X-Phrabit-Build":"27.1"}
        });
        if (response.status !== 200 || response.headers.get("content-type")?.split(";")[0] !== "application/json")
          throw Error("unavailable");
        const text = await response.text();
        if (!text || text.length > 2048) throw Error("unavailable");
        return text;
        """
        let value = try await web.callAsyncJavaScript(script, arguments: [
            "expected": "https://" + host, "encoded": encoded
        ], in: nil, contentWorld: .defaultClient)
        guard web.url == page, !web.isLoading, let raw = value as? String, raw.utf8.count <= 2048
        else { throw CancellationError() }
        return GuestCheckJSONAPI.Reply(status: 200, body: Data(raw.utf8))
    }
}
