import hashlib
import json
import os
import time
import io
import plistlib
import subprocess
import sys
import tarfile
from pathlib import Path, PurePosixPath

HERE = Path(__file__).resolve().parent
BASE = "b635cb494f38d47042928965a9a369f996f2d034"
UPDATE = "0c618a72bbdfa0688fbb28ba5e7ef89aee8ee5f5"
APP = "com.phrabit.check0c618a72"
LABEL = "検証専用"
MARKER = b"PHRABIT-UNSIGNED-LAUNCH-ONLY"
DIGEST = hashlib.sha256(MARKER).hexdigest()
PAGE = "launch.html"


def require(valid, reason):
    if not valid:
        raise ValueError(reason)


def snapshot(repo, revision, name):
    root = "native/ios/" + name
    data = subprocess.check_output(["git", "archive", "--format=tar", revision, root], cwd=repo)
    files = {}
    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
        for member in archive:
            if member.isdir():
                continue
            path = PurePosixPath(member.name).relative_to(root)
            require(member.isfile() and ".." not in path.parts and
                    not any(char in member.name for char in "\\:"), "Unexpected source file")
            files[str(path)] = archive.extractfile(member).read()
    return files


def substitute(text, old, new):
    require(text.count(old) == 1, "Source changed: " + old[:50])
    return text.replace(old, new)


def section(text, start, end, replacement):
    before, remainder = text.split(start, 1)
    after = remainder.split(end, 1)[1]
    return before + replacement + end + after


def project(text):
    text = substitute(text, "    CODE_SIGN_STYLE: Automatic",
                      "    CODE_SIGNING_ALLOWED: NO\n    CODE_SIGNING_REQUIRED: NO")
    text = substitute(text, "PRODUCT_BUNDLE_IDENTIFIER: com.phrabit.app\n",
                      "PRODUCT_BUNDLE_IDENTIFIER: " + APP + "\n")
    text = substitute(text, "PRODUCT_BUNDLE_IDENTIFIER: com.phrabit.app.control",
                      "PRODUCT_BUNDLE_IDENTIFIER: " + APP + ".control")
    text = substitute(text, "../../../public/icons/icon-512.png", PAGE)
    text = section(text, "    entitlements:\n", "    info:\n", "")
    text = section(text, "        PhrabitTextPilotHost:", "        UILaunchScreen:",
                   "        LSRequiresIPhoneOS: true\n")
    text = text.replace("CFBundleDisplayName: Phrabit", "CFBundleDisplayName: " + LABEL)
    require(text.count("CFBundleDisplayName: " + LABEL) == 2, "Display name")
    for banned in ("com.phrabit.app", "com.phrabit.accounts", "PHRABIT_", "entitlements:",
                   "CFBundleURL", "UsageDescription", "DEVELOPMENT_TEAM", "PROVISIONING_PROFILE"):
        require(banned not in text, "Disallowed setting: " + banned)
    return text


def controller(text):
    text = substitute(text, "private let config = GuestTabsConfiguration()",
                      "private let config: GuestTabsConfiguration? = nil")
    text = section(text, "    override init() {", "    private var canUseInput:", '''    private let example = Bundle.main.url(forResource: "PAGE_NAME", withExtension: "html")

    private func isExample(_ url: URL?) -> Bool {
        guard let url, let example, url.isFileURL, url.query == nil, url.fragment == nil else { return false }
        return url.resolvingSymlinksInPath() == example.resolvingSymlinksInPath()
    }

    override init() {
        super.init()
        guard Bundle.main.bundleIdentifier == "APP_ID",
              Bundle.main.infoDictionary?.keys.contains(where: { $0.hasPrefix("Phrabit") }) == false,
              Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") == nil,
              example != nil else { return }
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: settings)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web = view
        load()
    }

'''.replace("PAGE_NAME", PAGE[:-5]).replace("APP_ID", APP))
    text = section(text, "    func load() {", "    func changePhase(", '''    func load() {
        guard let example else { return }
        failed = false
        web?.loadFileURL(example, allowingReadAccessTo: example)
    }

''')
    text = substitute(text, "pendingUntil > ProcessInfo.processInfo.systemUptime, config?.permits(web?.url) == true",
                      "pendingUntil > ProcessInfo.processInfo.systemUptime, isExample(web?.url)")
    text = substitute(text, "action.targetFrame?.isMainFrame == true && config?.permits(action.request.url) == true",
                      "action.targetFrame?.isMainFrame == true && isExample(action.request.url)")
    require(all(value not in text for value in ["addScriptMessageHandler", "addUserScript", "web?.load(",
                                                 "settings.websiteDataStore = .default", "GuestTabsConfiguration()"]),
            "Unexpected native link")
    text = substitute(text, "        refreshInput()\n        requestTranslationTab()", '''        refreshInput()
        requestTranslationTab()
        #if targetEnvironment(simulator)
        guard isExample(webView.url) else { return }
        let probe = """
        document.body.textContent.trim() === 'PHRABIT-UNSIGNED-LAUNCH-ONLY' &&
        location.protocol === 'file:' && window.webkit?.messageHandlers?.phrabitApp === undefined
        """
        webView.evaluateJavaScript(probe) { result, error in
            if error == nil, result as? Bool == true {
                let marker = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-ready")
                try? Data("ready".utf8).write(to: marker, options: .atomic)
            }
        }
        #endif''')
    return text


def verify_plists(app, control):
    for info, expected in ((app, APP), (control, APP + ".control")):
        require(info.get("CFBundleIdentifier") == expected and info.get("CFBundleDisplayName") == LABEL,
                "Wrong installation target")
        require(not any(key.startswith(("Phrabit", "CFBundleURL", "NSMicrophone", "NSSpeechRecognition",
                                        "UIBackgroundModes", "NSAppTransportSecurity")) for key in info),
                "Configuration is not isolated")
    require(control["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
            "Wrong extension")


def verify_bundle(bundle):
    plugins = list((bundle / "PlugIns").iterdir())
    require(len(plugins) == 1 and plugins[0].name == "PhrabitCaptureControl.appex", "Plug-ins")
    verify_plists(*(plistlib.loads((item / "Info.plist").read_bytes()) for item in (bundle, plugins[0])))
    require(not any(path.name in ("embedded.mobileprovision", "_CodeSignature") for path in bundle.rglob("*")),
            "Expected an unsigned build")
    require(hashlib.sha256((bundle / PAGE).read_bytes()).hexdigest() == DIGEST, "Wrong HTML")


def stage(repo, destination):
    page = MARKER
    paths = ("GuestBeta/", "Shared/", "Control/", "Core/", "GuestAttest/", "App/Assets.xcassets/")
    sources = {"App/AudioRecorder.swift", "App/CaptureM4AEncoder.swift", "App/CaptureBrowserLogin.swift"}
    files = {name: data for name, data in snapshot(repo, BASE, "PhrabitCapture").items()
             if name.startswith(paths) or name in sources}
    changes = snapshot(repo, UPDATE, "OriginalUpdate")
    require(len(changes) == 14, "Unexpected overlay")
    files.update(changes)
    files[PAGE] = page

    def transform(path, change):
        files[path] = change(files[path].decode("utf-8").replace("\r\n", "\n")).encode("utf-8")

    transform("guest-tabs.yml", project)
    transform("GuestBeta/GuestTabsApp.swift", controller)
    transform("Control/PhrabitCaptureControl.swift", lambda text: substitute(
        text, "com.phrabit.quickcapture.record", APP + ".open").replace('"Phrabit"', '"検証専用"')
        .replace('"話して翻訳"', '"見本を開く"').replace("音声翻訳の録音画面を開きます。試作版の訳文は固定サンプルです。", "見本を開きます。録音はしません。"))
    transform("Shared/OpenRecorderIntent.swift", lambda text: substitute(
        text, '"話して翻訳"', '"検証専用の見本を開く"').replace('"Phrabitの画面"', '"検証専用の画面"').replace('"音声翻訳"', '"見本"'))
    require(b".requiresLocalDeviceAuthentication" in files["Shared/OpenRecorderIntent.swift"], "Authentication")
    require(files["Shared/CaptureLaunchRequest.swift"] == changes["Shared/CaptureLaunchRequest.swift"], "Shortcut")
    require(all(files[name] == data for name, data in changes.items() if name.startswith("OriginalInput/")), "Input changed")
    require(not destination.exists(), "Refuse to replace a previous build")
    destination.mkdir()
    for path, data in files.items():
        output = destination / path
        output.parent.mkdir(exist_ok=True, parents=True)
        with output.open("xb") as stream:
            stream.write(data)
    print("New local unsigned staging folder:", destination.name)



def sim(*args, timeout=150):
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout).strip()


def prepare_phone(root):
    devices = json.loads(sim("list", "devices", "available", "-j"))["devices"]
    phones = [(runtime, device["name"], device["udid"]) for runtime, group in devices.items()
              if ".iOS-" in runtime and int(runtime.split(".iOS-")[1].split("-")[0]) >= 18
              for device in group if device["name"].startswith("iPhone") and device["state"] == "Shutdown"]
    require(phones, "No compatible preinstalled simulator")
    runtime, model, phone = max(phones, key=lambda entry: (
        "-iPhone" not in entry[0], entry[0], "Pro" not in entry[1], "Max" not in entry[1]))
    print("Starting simulator before compilation:", runtime, model, flush=True)
    sim("boot", phone, timeout=360)
    (root / "phone-id").write_text(phone, encoding="ascii")


def simulator(product, root):
    phone = (root / "phone-id").read_text(encoding="ascii")
    try:
        sim("bootstatus", phone, "-b", timeout=480)
        print("Simulator ready", flush=True)
        sim("install", phone, str(product))
        folder = Path(sim("get_app_container", phone, APP, "data"))
        marker = folder / "tmp" / "fixture-ready"
        require(not marker.exists(), "Unexpected simulator data")
        sim("launch", phone, APP)
        for attempt in range(100):
            if marker.is_file() and marker.read_bytes() == b"ready":
                print("PASS: isolated native launch and local WebKit marker; no product UI or account bridge")
                return
            time.sleep(1)
        raise RuntimeError("No verified UI on simulator")
    finally:
        sim("shutdown", phone, timeout=180)


if __name__ == "__main__":
    require(os.getenv("GITHUB_REPOSITORY") == "renponpon/phrabit-ios-prototype" and
            os.getenv("GITHUB_REF") == "refs/heads/main" and os.getenv("GITHUB_EVENT_NAME") == "workflow_dispatch" and
            os.getenv("GITHUB_RUN_ATTEMPT") == "1", "Not a first manual main build")
    root = Path(os.environ["RUNNER_TEMP"]) / "PhrabitCapture"
    if sys.argv[1:] == ["stage"]:
        stage(HERE.parent, root)
    elif sys.argv[1:] == ["boot"]:
        prepare_phone(root.parent)
    elif sys.argv[1:] == ["verify"]:
        verify_bundle(root.parent / "Device/Build/Products/Release-iphoneos/PhrabitCapture.app")
        print("PASS: unsigned app and control, separate identifiers, no login routes, no configured hosts")
    elif sys.argv[1:] == ["launch"]:
        product = root.parent / "Simulator/Build/Products/Release-iphonesimulator/PhrabitCapture.app"
        verify_bundle(product)
        simulator(product, root.parent)
    else:
        raise SystemExit("Unsupported step")
