from hashlib import sha256
from pathlib import Path

APP = "GuestBeta/GuestTabsApp.swift"
BRIDGE = "OriginalInput/IntegratedBridge.swift"
PINS = {
    APP: "26cbebc09178de5e7acada3ad6cf1a039431590f4342759213a3f3ec3e6f401a",
    BRIDGE: "70f57f59bc443fd1c7cf85816e69b8b4094bfbfe6750ec82525f5af397e7d327",
}


def edit(source, before, after, count=1):
    if source.count(before) != count:
        raise ValueError("Unexpected original app structure: " + before[:50])
    return source.replace(before, after)


def section(source, start, stop, replacement):
    left = source.index(start)
    right = source.index(stop, left)
    return edit(source, source[left:right], replacement)


def integrate_bridge(source):
    source = edit(source, '    private static let gesture = """\n',
                  '    private static let gesture = """\n    let watchLesson = false;\n')
    source = edit(source, "    var translationCompleted: ((String, String) -> Void)?", """    var lessonGate: OwnerLessonGate?
    var mayExplain: (() -> Bool)?""")
    source = edit(source, "page: URL, time: ContinuousClock.Instant)?",
                  "page: URL, time: ContinuousClock.Instant, lesson: UUID?)?")
    source = edit(source, "      window.webkit.messageHandlers.phrabitChosen.postMessage({ action, source }).catch(() => {});", """      const lesson = action === 'translate' && button.dataset.phrabitExplain === 'translation' ? 'yes' : 'no';
      watchLesson = lesson === 'yes';
      window.webkit.messageHandlers.phrabitChosen.postMessage({ action, source, lesson }).catch(() => {});
    }, true);
    const dismissLesson = () => {
      if (!watchLesson) return;
      watchLesson = false;
      window.webkit.messageHandlers.phrabitChosen.postMessage({action:'dismissLesson'}).catch(() => {});
    };
    document.addEventListener('input', dismissLesson, true);
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState !== 'visible') dismissLesson();""")
    source = edit(source, "            generation = UUID()", """            lessonGate?.clear()
            generation = UUID()""")
    source = edit(source, '        if message.name == "phrabitChosen" {\n            ticket = nil', """        if message.name == "phrabitChosen" {
            ticket = nil
            lessonGate?.clear()
            if action == "dismissLesson" { replyHandler(true, nil); return }""")
    source = edit(source, "            ticket = (action, text, page, .now)", """            let time = ContinuousClock.Instant.now
            let eligible = action == "translate" && body["lesson"] == "yes" && mayExplain?() == true && approved(text)
            let lesson = lessonGate?.tap(page: page, source: text, authorized: eligible, now: time)
            ticket = (action, text, page, time, lesson)""")
    source = edit(source, '            if action == "leave", home?.id == id { home = nil }', """            if action == "cancel" { lessonGate?.clear() }
            if action == "leave", home?.id == id { home = nil }""")
    source = edit(source, "                    let result = try await self.session.submit(request, permitsTerra: allowed) {",
                  """                    let grant = allowed && service != nil && self.mayExplain?() == true
                        ? self.lessonGate?.bind(consent?.lesson, request: request.rawID, account: body["accountId"],
                                                page: page, source: request.source) : nil
                    defer { self.lessonGate?.abandon(grant) }
                    let result = try await self.session.submit(request, permitsTerra: allowed) {""")
    source = edit(source, """                    if result["engine"] == "terra", let text = result["text"] {
                        self.translationCompleted?(request.source, text)
                    }""", """                    if self.mayExplain?() == true {
                        self.lessonGate?.complete(grant, result: result, page: page)
                    }""")
    source = edit(source, 'private var home: (id: UUID, language: String)?', 'private var home: (id: UUID, language: String, owner: String?)?')
    source = edit(source, 'home = (id, language)', 'home = (id, language, body["prepareOwner"])')
    source = edit(source, 'try await self.session.startInput(id: home.id, language: "ja", fromAuthenticatedShortcut: true)', 'try await self.session.startInput(id: home.id, language: "ja", fromAuthenticatedShortcut: true)\n                if self.generation == token, self.recording == home.id, self.validPage == page,\n                   let owner = home.owner, let transport = self.online() as? OwnerTerra {\n                    transport.prepareDevice(for: owner)\n                }')
    source = edit(source, 'try await self.session.startInput(id: id, language: "ja", fromAuthenticatedShortcut: false)', 'try await self.session.startInput(id: id, language: "ja", fromAuthenticatedShortcut: false)\n                    if self.generation == token, self.recording == id, self.validPage == page,\n                       let owner = body["prepareOwner"], let transport = self.online() as? OwnerTerra {\n                        transport.prepareDevice(for: owner)\n                    }')
    gate = Path(__file__).with_name("OwnerLessonGate.swift").read_text(encoding="utf8")
    return source + "\n" + gate.removeprefix("import Foundation\n")


def integrate_app(source):
    source = edit(source, "    private var translationSource: String?\n    private var translationTarget: String?",
                  "    private let ownerLesson = OwnerLessonGate()")
    source = section(source, "          if (explain &&", "          const button = event.target.closest('button[data-phrabit-mic]",
                     """          if (explain && !explain.closest('[inert]') && location.pathname === '/library' &&
              explain.dataset.phrabitExplain === 'retry') {
            window.webkit.messageHandlers.phrabitTap.postMessage('explanation');
            return;
          }
""")
    source = section(source, "            adapter.translationCompleted =", "            input = adapter",
                     """            adapter.lessonGate = ownerLesson
            adapter.mayExplain = { [weak self] in
                guard let self else { return false }
                return self.canUseTerra && self.explanationAvailable && self.explanationID == nil
            }
""")
    source = section(source, "                translationSource = nil\n                translationTarget = nil",
                     "            #endif", """                ownerLesson.clear()
                explanationUntil = 0
                if message.body as? String == "explanation", web?.url?.path == "/library" {
                    explanationUntil = ProcessInfo.processInfo.systemUptime + 10
                }
            }
""")
    source = section(source, "            let deadline = explanationUntil", "            let identifier = UUID()",
                     """            let deadline = explanationUntil
            explanationUntil = 0
            guard let proofPage = web, let approvedPage = proofPage.url, canUseTerra, explanationAvailable,
                  explanationID == nil, data.count == 3, let accountId = data["accountId"], let body = data["body"] else {
                ownerLesson.clear()
                replyHandler(nil, "unavailable")
                return
            }
            if approvedPage.path == "/library" {
                ownerLesson.clear()
                guard deadline > ProcessInfo.processInfo.systemUptime else { replyHandler(nil, "tap"); return }
            } else if !ownerLesson.consume(page: approvedPage, account: accountId, body: body) {
                replyHandler(nil, "lessonBinding")
                return
            }
""")
    for spaces in ("        ", "            "):
        source = edit(source, spaces + "translationSource = nil\n" + spaces + "translationTarget = nil",
                      spaces + "ownerLesson.clear()")
    source = edit(source, "if !active { explanationUntil = 0; explanationID = nil }",
                  "if !active { ownerLesson.clear(); explanationUntil = 0; explanationID = nil }")
    source = edit(source, "self?.explanationID == identifier && self?.explanationAvailable == true && self?.canUseTerra == true",
                  """self?.explanationID == identifier && self?.explanationAvailable == true && self?.canUseTerra == true &&
                self?.web === proofPage && proofPage.url == approvedPage""")
    source = edit(source, "guard explanationID == identifier, explanationAvailable else { throw CancellationError() }",
                  """guard explanationID == identifier, explanationAvailable, canUseTerra, web === proofPage,
                          proofPage.url == approvedPage else { throw CancellationError() }""")
    source = edit(source, '        if data["action"] == "login" || data["action"] == "revoke" {',
                  '        if data["action"] == "login" || data["action"] == "revoke" {\n            ownerLesson.clear()')
    return source


def candidate(files):
    for name, pin in PINS.items():
        if sha256(files[name]).hexdigest() != pin:
            raise ValueError("Not the reviewed isolated owner build")
    result = files.copy()
    result[APP] = integrate_app(files[APP].decode()).encode()
    result[BRIDGE] = integrate_bridge(files[BRIDGE].decode()).encode()
    return result


OUTPUTS = {
    APP: "9522ae7ac75ee1dbb1b89d40ecaaf93282c64e296674902b8b4e62c6bd34b380",
    BRIDGE: "5f6a662c13791037811999d7c6377480012430545376731b750a99aea2d88baf",
}


def stage(folder, temporary):
    root = Path(folder).resolve(strict=True)
    relative = root.relative_to(Path(temporary).resolve(strict=True))
    if (not relative.parts or not relative.parts[0].startswith("owner.") or
            relative.parts[1:] != ("source", "native", "ios", "PhrabitCapture")):
        raise ValueError("Not temporary unsigned diagnostics")
    raw = (root / "guest-tabs.yml").read_bytes()
    if sha256(raw).hexdigest() != "85ecf0152baa43170b80f248367820be7005046a7f7f78eb3db9ea5b2979a448":
        raise ValueError("Not the reviewed owner diagnostic manifest")
    manifest = raw.decode()
    if (not all(entry in manifest for entry in ('CODE_SIGNING_ALLOWED: "NO"', 'CODE_SIGNING_REQUIRED: "NO"',
                                               'PhrabitOriginalBuild: "43.6"')) or
            "DEVELOPMENT_TEAM" in manifest or manifest.count("https://") != 3 or manifest.count(".invalid") != 3):
        raise ValueError("Not unsigned or connected")
    inputs = {}
    for name in PINS:
        path = root / name
        if not path.is_file() or path.resolve(strict=True) != path or path.stat().st_nlink != 1:
            raise ValueError("Unexpected diagnostic file")
        inputs[name] = path.read_bytes()
    result = candidate(inputs)
    if {name:sha256(data).hexdigest() for name,data in result.items()} != OUTPUTS:
        raise ValueError("Unreviewed lesson inputs")
    for name,data in result.items():
        (root / name).write_bytes(data)


if __name__ == "__main__":
    import os
    import sys
    expected = {
        "GITHUB_ACTIONS": "true", "GITHUB_JOB": "verify", "GITHUB_EVENT_NAME": "workflow_dispatch",
        "GITHUB_REPOSITORY": "renponpon/phrabit-ios-prototype", "GITHUB_REF": "refs/heads/main",
        "GITHUB_WORKFLOW_REF": "renponpon/phrabit-ios-prototype/.github/workflows/original-owner-unsigned.yml@refs/heads/main",
    }
    if (sys.platform != "darwin" or sys.argv[1:] != ["stage"] or
            any(os.getenv(name) != value for name,value in expected.items()) or
            any(key.startswith(("ASC_", "IOS_SIGNING_", "PB_ORIGINAL_", "APPLE_TEAM_ID")) for key in os.environ)):
        raise SystemExit("Manual unsigned owner check only")
    stage(os.environ["ORIGINAL_APP"], os.environ["RUNNER_TEMP"])
    print("PASS: two reviewed disposable inputs, no signing")
