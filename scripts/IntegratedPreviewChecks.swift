import Foundation

@main
enum IntegratedPreviewChecks {
    @MainActor
    static func main() {
        TrialLaunch.enqueue()
        precondition(TrialLaunch.take() != nil)
        precondition(TrialLaunch.take() == nil)
        TrialLaunch.enqueue()
        TrialLaunch.clear()
        precondition(TrialLaunch.take() == nil)
        let host = "phrabit-integration-preview-synthetic-renponpons-projects.vercel.app"
        let root = URL(string: "https://" + host + "/")!
        precondition(IntegratedPreviewRoute.destination(host: host, bundle: "com.phrabit.accounts", version: "23.1") == nil)
        for path in ["", "add", "drill", "library", "conversation", "learning", "data-safety"] {
            precondition(IntegratedPreviewRoute.allows(URL(string: root.absoluteString + path)!, root: root, login: false))
        }
        for path in ["https://vercel.com/login", "https://www.vercel.com/", root.absoluteString + ".well-known/vercel/sso-api"] {
            let url = URL(string: path)!
            precondition(IntegratedPreviewRoute.allows(url, root: root, login: true))
            precondition(!IntegratedPreviewRoute.allows(url, root: root, login: false))
        }
        for path in ["http://" + host, "https://" + host + ".invalid/", "https://" + host + ":443/",
                     "https://user@" + host + "/", "https://vercel.com.invalid/",
                     root.absoluteString + "api/phrases", root.absoluteString + "pilot.html"] {
            let url = URL(string: path)!
            precondition(!IntegratedPreviewRoute.allows(url, root: root, login: true))
        }
        for path in ["?login=1", "#login", "drill?practice=once"] {
            precondition(!IntegratedPreviewRoute.allows(URL(string: root.absoluteString + path)!, root: root, login: false))
        }
        print("Integration preview routing checks passed")
    }
}
