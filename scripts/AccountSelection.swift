extension OriginalAccountBridge {
    private func showAccountChoice(purpose: String, nonce: String, page: URL,
                                   reply: @escaping (Any?, String?) -> Void) {
        guard let presenter = web?.window?.rootViewController, presenter.presentedViewController == nil,
              nonce.utf8.count == 64, nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { reply(nil, "unavailable"); return }
        let prompt = AccountPrompt(page: UUID(), nonce: nonce, purpose: purpose, reply: reply)
        let host = UIHostingController(rootView: AccountPromptView(prompt: prompt) { [weak self] identifier, choice in
            guard let self, self.login == identifier, self.choiceController != nil else { return }
            self.choiceController?.dismiss(animated: false)
            self.choiceController = nil
            Task { @MainActor in
                for _ in 0..<20 where self.login == identifier && self.page == nil {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard self.login == identifier else { return }
                guard self.page == page else { self.cancelChoice(); return }
                self.login = nil
                self.choiceReply = nil
                if choice["provider"] == "google" && (purpose == "login" || purpose == "linked") {
                    self.ticket = ("google", page, .now.advanced(by: .seconds(10)))
                }
                reply(choice, nil)
            }
        })
        host.isModalInPresentation = true
        login = prompt.id
        choiceController = host
        choiceReply = reply
        presenter.present(host, animated: true)
        let identifier = prompt.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            if self?.login == identifier { self?.cancelChoice() }
        }
    }

    private func cancelChoice() {
        guard let pending = choiceReply else { return }
        choiceReply = nil
        login = nil
        choiceController?.dismiss(animated: false)
        choiceController = nil
        pending(["failure": "cancelled"], nil)
    }
}
