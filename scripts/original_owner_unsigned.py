import hashlib
import io
import plistlib
import subprocess
import sys
import tarfile
from pathlib import Path, PurePosixPath

BASE = "b635cb494f38d47042928965a9a369f996f2d034"
UPDATE = "0c618a72bbdfa0688fbb28ba5e7ef89aee8ee5f5"
ORIGINAL = "com.phrabit.app"
OWNER = "com.phrabit.check0c618a72"
BUILD = "43.9"
DIAGNOSTIC_SWIFT = {
    "IntegratedBridge.swift": "fb39ec2e05b702b84014a6eee6f044925b16c25406793e16c5965a7fb966278f",
    "IntegratedSession.swift": "4dd26abda97e5e81499d9d487e1d87e62f31e2c45f60fe35bf7fc37c54f875d7",
    "LocalTranslation.swift": "9871417f42aac579890f504a061bcd586ad29c938c74bd4a87a77e85bd622fa3",
    "TrialTranslator.swift": "a51a515dbc32101e99efba1f45fca0b419776f0e5fb42de5f22bbe7adb867997",
}
PREVIEW_HOST = "owner-preview.vercel.app.invalid"
LOGIN_HOST = "owner-auth.supabase.co.invalid"
ORIGINS = {"PhrabitTabsOrigin": "https://" + PREVIEW_HOST, "PhrabitGuestAPIOrigin": "https://" + PREVIEW_HOST,
           "PhrabitTabsAuthOrigin": "https://" + LOGIN_HOST, "PhrabitTextPilotHost": ""}


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def snapshot(repo, commit, name):
    prefix = "native/ios/" + name
    data = subprocess.check_output(["git", "archive", "--format=tar", commit, prefix], cwd=repo)
    files = {}
    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
        for member in archive:
            if member.isdir():
                continue
            relative = PurePosixPath(member.name).relative_to(prefix)
            require(member.isfile() and ".." not in relative.parts and not any(char in member.name for char in "\\:"), "Source path")
            files[str(relative)] = archive.extractfile(member).read()
    return files


def replace(text, before, after, count=1):
    require(text.count(before) == count, "Source mismatch: " + before)
    return text.replace(before, after)


def project(text):
    text = text.replace("\r\n", "\n")
    text = replace(text, ORIGINAL, OWNER, 3)
    require("CFBundleVersion:" not in text and "CFBundleShortVersionString:" not in text, "Unexpected version keys")
    text = replace(text, "        CFBundleDisplayName: Phrabit\n",
                   "        CFBundleDisplayName: 検証専用\n"
                   '        CFBundleVersion: "$(CURRENT_PROJECT_VERSION)"\n'
                   '        CFBundleShortVersionString: "$(MARKETING_VERSION)"\n', 2)
    text = replace(text, 'MARKETING_VERSION: "0.1.0"', 'MARKETING_VERSION: "1.0"')
    text = replace(text, 'CURRENT_PROJECT_VERSION: "1"', f'CURRENT_PROJECT_VERSION: "{BUILD}"')
    text = replace(text, "CODE_SIGN_STYLE: Automatic", 'CODE_SIGNING_ALLOWED: "NO"\n    CODE_SIGNING_REQUIRED: "NO"')
    text = replace(text, "$(PHRABIT_ORIGINAL_ALLOWED_BUILD)", f'"{BUILD}"')
    for key in ["ORIGINAL_TERRA_HOST", "TABS_ORIGIN", "GUEST_API_ORIGIN", "TABS_AUTH_ORIGIN"]:
        text = replace(text, "$(PHRABIT_" + key + ")", '""')
    require("PHRABIT_" not in text and "https://" not in text and "DEVELOPMENT_TEAM" not in text, "Connection or signing settings")
    require("com.apple.developer.devicecheck.appattest-environment: production" in text, "App Attest removed")
    return text


def owner_swift(name, count):
    text = Path(__file__).with_name(name).read_text(encoding="utf8")
    text = replace(text, "43.6", BUILD, count)
    if name == "OwnerAccess.swift":
        text = replace(text, "AA7A1266-BDC1-4D58-BB6B-7E0DD1D20DD1", "B32662E4-E441-4374-9D18-F9E2724386FD")
    return text


def sources(repo):
    roots = ("GuestBeta/", "Control/", "Shared/", "Core/", "GuestAttest/", "App/Assets.xcassets/")
    helpers = {"App/CaptureBrowserLogin.swift", "App/AudioRecorder.swift", "App/CaptureM4AEncoder.swift"}
    files = {path: data for path, data in snapshot(repo, BASE, "PhrabitCapture").items()
             if path.startswith(roots) or path in helpers}
    update = snapshot(repo, UPDATE, "OriginalUpdate")
    require(len(update) == 14, "Original update")
    files.update(update)
    files["guest-tabs.yml"] = project(files["guest-tabs.yml"].decode()).encode()
    setup = owner_swift("OwnerDeviceSetup.swift", 2).encode()
    require(f'OriginalInputOptions.build == "{BUILD}"'.encode() in setup, "Device setup build")
    files["OriginalInput/OwnerDeviceSetup.swift"] = setup
    for path, data in list(files.items()):
        if not path.endswith(".swift"):
            continue
        text = data.decode()
        if path in ("OriginalInput/OriginalInputOptions.swift", "GuestBeta/GuestTabsConfiguration.swift",
                    "Core/Sources/PhrabitCaptureCore/CaptureAuthConfiguration.swift"):
            text = replace(text, ORIGINAL, OWNER)
            if path == "OriginalInput/OriginalInputOptions.swift":
                text = text.replace("\r\n", "\n")
                start = text.index('                Section("Terra") {')
                end = text.index('            }\n            .navigationTitle("翻訳と音声")', start)
                require("useTerra(browser)" in text[start:end], "Unexpected settings")
                text = text[:start] + "                OwnerDeviceSetup()\n" + text[end:]
        elif path == "GuestAttest/Sources/PhrabitGuestAttest/AppleGuestAttest.swift":
            text = replace(text, ORIGINAL, OWNER, 2)
        elif path == "Core/Tests/PhrabitCaptureCoreTests/CaptureAccessTests.swift":
            text = text.replace(ORIGINAL, OWNER).replace(ORIGINAL.upper(), OWNER.upper())
        elif path == "Control/PhrabitCaptureControl.swift":
            text = replace(text, "com.phrabit.quickcapture.record", OWNER + ".record")
            text = replace(text, '"Phrabit"', '"検証専用"', 2)
            text = replace(text, "試作版の訳文は固定サンプルです。", "検証専用です。")
        elif path == "Shared/OpenRecorderIntent.swift":
            text = replace(text, '"話して翻訳"', '"話して翻訳（検証専用）"')
            text = replace(text, '"Phrabitの画面"', '"検証専用の画面"')
        require(ORIGINAL not in text.lower() and "com.phrabit.accounts" not in text.lower(), "Mixed identity: " + path)
        files[path] = text.encode()
    require(b".requiresLocalDeviceAuthentication" in files["Shared/OpenRecorderIntent.swift"], "Shortcut")
    for path, data in update.items():
        if path not in ("OriginalInput/OriginalInputOptions.swift", "guest-tabs.yml"):
            require(files[path] == data, "Original input or controller modified")
    require(not any(path.endswith((".html", ".p8", ".p12", ".mobileprovision")) for path in files), "Unexpected asset")
    return files


def connected(files):
    def read(name):
        return files[name].decode().replace("\r\n", "\n")

    def write(name, text):
        files[name] = text.encode()

    project = read("guest-tabs.yml")
    for key, host in [("TabsOrigin", PREVIEW_HOST), ("GuestAPIOrigin", PREVIEW_HOST), ("TabsAuthOrigin", LOGIN_HOST)]:
        project = replace(project, 'Phrabit' + key + ': ""', 'Phrabit' + key + ': "https://' + host + '"')
    write("guest-tabs.yml", project)
    login = read("GuestBeta/GuestTabsConfiguration.swift")
    login = replace(login, 'suffix: ".vercel.app"', 'suffix: ".vercel.app.invalid"', 2)
    login = replace(login, 'suffix: ".supabase.co"', 'suffix: ".supabase.co.invalid"')
    start = login.index("        guard let webHost = web.host")
    end = login.index("        #endif", start)
    require("beta-web" in login[start:end] and "beta-voice" in login[start:end], "Unexpected login configuration")
    login = login[:start] + '''        guard web.absoluteString == OwnerAccess.origin, api == web,
              auth.absoluteString == "https://owner-auth.supabase.co.invalid",
              OriginalInputOptions.build == "43.9" else { return nil }
''' + login[end:]
    login = replace(login, "    init?(", "    @MainActor init?(")
    start = login.index("        #if PHRABIT_TABS_DEVICE_ONLY", login.index("    func exchange("))
    end = login.index("\n    }\n}", start)
    require("URLSession" in login[start:end], "Missing legacy transport")
    login = login[:start] + "        throw GuestBetaTranslation.Failure.unavailable" + login[end:]
    write("GuestBeta/GuestTabsConfiguration.swift", login)

    app = read("GuestBeta/GuestTabsApp.swift")
    app = replace(app, "    @StateObject private var tabs = GuestTabsController()",
                  "    @StateObject private var tabs = GuestTabsController()\n    @State private var authorized = false\n    @State private var attempt = UUID()")
    app = replace(app, "                if let web = tabs.web {", '''                if !authorized && tabs.web != nil {
                    VStack {
                        Text("検証専用・Vercelで本人確認")
                        OwnerAccess { authorized = true; tabs.load() }.id(attempt)
                        Button("接続し直す") { attempt = UUID() }
                    }
                } else if let web = tabs.web {''')
    app = replace(app, "OriginalInputSettings(useTerra:", "OriginalInputSettings(ownerWeb: web, useTerra:")
    app = replace(app, 'Button("再読み込み") { tabs.load() }', 'Button("再読み込み") { authorized = false; attempt = UUID() }')
    app = replace(app, "settings.websiteDataStore = .default()", "settings.websiteDataStore = OwnerAccess.storage")
    app = replace(app, "\n        load()\n", "\n")
    app = replace(app, "        decisionHandler(action.targetFrame?.isMainFrame", '''        if action.targetFrame?.isMainFrame == true && action.request.url?.host == "vercel.com" {
            failed = true
            input?.setActive(false)
            connection?.invalidate()
        }
        decisionHandler(action.targetFrame?.isMainFrame''')
    app = replace(app, "private var connection: DailyConnection?", "private var connection: OwnerTerra?")
    app = replace(app, "phrabit.tabs.original.text-consent-v2", "phrabit.owner.436.text-consent-v1")
    start = app.index("    func connect(_ page: PilotBrowser)")
    end = app.index("    #endif", start)
    require("connection = DailyConnection(" in app[start:end], "Unexpected connection")
    app = app[:start] + '''    func connect(_ key: GuestAttestKey) {
        disconnect()
        guard let config, let web, config.permits(web.url), input != nil, inputSettings, active, !loggingIn,
              (try? betaStore.read()) == key, let marker = try? config.betaConsentMarker(for: key) else {
            connectionFailed = true
            return
        }
        UserDefaults.standard.set(marker, forKey: consentKey)
        connection = OwnerTerra(web: web, key: key) { [weak self] in self?.canUseTerra == true }
        refreshInput()
    }
''' + app[end:]
    app = replace(app, "guard explanationAvailable, explanationID == nil, deadline", "guard let proofPage = web, canUseTerra, explanationAvailable, explanationID == nil, deadline")
    app = replace(app, """self?.explanationID == identifier && self?.explanationAvailable == true
            }, exchange: config.exchange)""", """self?.explanationID == identifier && self?.explanationAvailable == true && self?.canUseTerra == true
            }, exchange: { path, headers, body in
                try await OwnerAccess.exchange(web: proofPage, path: path, headers: headers, body: body)
            })""")
    write("GuestBeta/GuestTabsApp.swift", app)
    options = read("OriginalInput/OriginalInputOptions.swift")
    options = replace(options,"struct OriginalInputSettings: View {","struct OriginalInputSettings: View {\n    let ownerWeb: WKWebView")
    options = replace(options, "let useTerra: (PilotBrowser)", "let useTerra: (GuestAttestKey)")
    for line in ["    @StateObject private var browser = PilotBrowser()", "    @State private var accepting = false",
                 "    @State private var opened = false", "    @State private var handedOff = false",
                 "            .onDisappear { if !handedOff { browser.close() } }"]:
        options = replace(options, line + "\n", "")
    write("OriginalInput/OriginalInputOptions.swift", replace(options, "OwnerDeviceSetup()",
          "OwnerDeviceSetup(ownerWeb: ownerWeb, useTerra: useTerra, disableTerra: disableTerra)"))
    write("OriginalInput/OwnerTerra.swift", owner_swift("OwnerTerra.swift", 1))
    setup = read("OriginalInput/OwnerDeviceSetup.swift")
    setup = replace(setup, "import SwiftUI", "import SwiftUI\nimport WebKit")
    setup = replace(setup, "struct OwnerDeviceSetup: View {", "struct OwnerDeviceSetup: View {\n    let ownerWeb: WKWebView")
    setup = replace(setup, "let config = GuestTabsConfiguration()", "GuestTabsConfiguration()?.permits(ownerWeb.url) == true")
    setup = replace(setup, "exchange: config.exchange)", """exchange: { path, headers, body in
                    try await OwnerAccess.exchange(web: ownerWeb, path: path, headers: headers, body: body)
                })""")
    write("OriginalInput/OwnerDeviceSetup.swift", setup)
    write("OriginalInput/OwnerAccess.swift", owner_swift("OwnerAccess.swift", 3))
    require(PREVIEW_HOST in read("OriginalInput/OwnerAccess.swift"), "Missing reserved endpoint")
    require(LOGIN_HOST in read("GuestBeta/GuestTabsConfiguration.swift"), "Missing reserved login")
    require('PhrabitTextPilotHost: ""' in project and project.count("https://") == 3, "Unexpected endpoint")
    require("CODE_SIGN_STYLE" not in project and "DEVELOPMENT_TEAM" not in project, "Signing settings")
    return files


def diagnostic_sources(repo, files):
    candidate = files.copy()
    for name, expected in DIAGNOSTIC_SWIFT.items():
        relative = "OriginalInput/" + name
        path = repo / "native/ios/OriginalUpdate" / relative
        require(relative in files and path.is_file() and not path.is_symlink(), "Unexpected diagnostic source")
        data = path.read_text(encoding="utf8").encode()
        require(hashlib.sha256(data).hexdigest() == expected and data != files[relative], "Diagnostic mismatch: " + name)
        require(not any(value in data.lower() for value in (b"com.phrabit.", b"https://", b"urlsession", b"nslog(")),
                "Unexpected identity, connection or logging: " + name)
        candidate[relative] = data
    bridge = "OriginalInput/IntegratedBridge.swift"
    candidate[bridge] = replace(candidate[bridge].decode(),
        "                    let request = try IntegratedTranslationRequest(body, confirmedText: consent?.source)",
        """                    var fields = body
                    let service = body["route"] == "preferTerra" ? self.online() as? OwnerTerra : nil
                    if body["route"] == "preferTerra" {
                        guard let service, let source = body["source"], body["direction"] == "ja-to-zh",
                              self.approved(source), source == consent?.source else { throw IntegratedSession.Issue.invalid }
                        try service.authorize(id, account: fields.removeValue(forKey: "accountId"),
                                              bearer: fields.removeValue(forKey: "authorization"), source: source)
                    }
                    defer { service?.discard(id) }
                    let request = try IntegratedTranslationRequest(fields, confirmedText: consent?.source)""").encode()
    return candidate


def integrated_sources(repo):
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    try:
        import owner_followup as lesson
    finally:
        sys.path.pop(0)
    files = lesson.candidate(diagnostic_sources(repo, connected(sources(repo))))
    require({name: hashlib.sha256(files[name]).hexdigest() for name in lesson.OUTPUTS} == lesson.OUTPUTS,
            "Unreviewed lesson handoff")
    files[lesson.APP] = replace(files[lesson.APP].decode(), "phrabit.owner.436.text-consent-v1",
                                "phrabit.owner.439.text-consent-v1").encode()
    options = "OriginalInput/OriginalInputOptions.swift"
    files[options] = replace(files[options].decode(), "phrabit.original.startAfterAuthentication",
                             "phrabit.owner.439.startAfterAuthentication").encode()
    manifest = files["guest-tabs.yml"].decode()
    require(hashlib.sha256(files["guest-tabs.yml"]).hexdigest() ==
            "1347c5efc91e624bab24370d9f3c6b9519ed9501640f819e83cb569d1a259b7c"
            and 'CODE_SIGNING_ALLOWED: "NO"' in manifest and 'CODE_SIGNING_REQUIRED: "NO"' in manifest
            and manifest.count(".invalid") == 3 and 'PhrabitOriginalBuild: "43.9"' in manifest,
            "Not the reviewed unsigned owner candidate")
    require(not any(b"43.6" in data or b"43.7" in data or b"43.8" in data for name, data in files.items() if name.endswith((".swift", ".yml"))),
            "Stale owner build")
    return files


def prepare(repo, destination):
    files = integrated_sources(repo)
    icon = subprocess.check_output(["git", "show", BASE + ":public/icons/icon-512.png"], cwd=repo)
    destination.mkdir()
    icon_path = destination / "public/icons/icon-512.png"
    icon_path.parent.mkdir(parents=True)
    icon_path.write_bytes(icon)
    for path, data in files.items():
        output = destination / "native/ios/PhrabitCapture" / path
        output.parent.mkdir(parents=True, exist_ok=True)
        with output.open("xb") as stream:
            stream.write(data)


def verify(bundle):
    plugins = list((bundle / "PlugIns").iterdir())
    require(len(plugins) == 1 and plugins[0].name == "PhrabitCaptureControl.appex", "Control")
    for path, expected in [(bundle, OWNER), (plugins[0], OWNER + ".control")]:
        info = plistlib.loads((path / "Info.plist").read_bytes())
        require(info["CFBundleIdentifier"] == expected and info["CFBundleDisplayName"] == "検証専用", "Installed identity")
        require(info["CFBundleVersion"] == BUILD and info["CFBundleShortVersionString"] == "1.0", "Version")
        require(not (path / "embedded.mobileprovision").exists() and not (path / "_CodeSignature").exists(), "Not unsigned")
        if path == bundle:
            require(info.get("PhrabitOriginalBuild") == BUILD, "Original build marker")
            require([scheme for item in info["CFBundleURLTypes"] for scheme in item["CFBundleURLSchemes"]] == [OWNER], "Login")
            for key, value in ORIGINS.items():
                require(info.get(key) == value, "Unexpected connection")
        else:
            require(info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension", "Control type")
    require(not list(bundle.rglob("*.html")), "Unexpected HTML")


if __name__ == "__main__":
    require(len(sys.argv) == 3, "Expected stage-diagnostics or verify and path")
    if sys.argv[1] == "stage-diagnostics":
        prepare(Path.cwd(), Path(sys.argv[2]))
    else:
        require(sys.argv[1] == "verify", "Unknown operation")
        verify(Path(sys.argv[2]))
