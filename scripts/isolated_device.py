import base64
import gzip
import hashlib
import re
import runpy
import secrets
import tempfile
from contextlib import ExitStack
from datetime import datetime, timezone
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
DIGEST = "32de96d4024fc9af1d8cabda6b591edd8011442894c141dd86aab97b05e036e5"
PAGE = "check-" + DIGEST[:12] + ".html"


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
        for (let attempt = 0; attempt < 150; attempt++) {
            if (location.protocol === 'file:' && window.webkit?.messageHandlers?.phrabitApp === undefined &&
                document.getElementById('preserved')?.textContent.includes('8 / 8') === true &&
                document.querySelector('#translation-input')?.readOnly === true &&
                document.querySelector('#translation-input').value.length > 0 &&
                document.querySelector('button[data-phrabit-submit="text"]') !== null &&
                document.querySelector('nav')?.getBoundingClientRect().width > 250) return true;
            await new Promise(resolve => setTimeout(resolve, 100));
        }
        return false;
        """
        webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { outcome in
            if case let .success(result) = outcome, result as? Bool == true {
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


def verify_bundle(bundle, signed=False):
    plugins = list((bundle / "PlugIns").iterdir())
    require(len(plugins) == 1 and plugins[0].name == "PhrabitCaptureControl.appex", "Plug-ins")
    verify_plists(*(plistlib.loads((item / "Info.plist").read_bytes()) for item in (bundle, plugins[0])))
    if not signed:
        require(not any(path.name in ("embedded.mobileprovision", "_CodeSignature") for path in bundle.rglob("*")),
                "Expected an unsigned build")
    require(not (bundle / "launch.html").exists(), "Launch-only build cannot proceed")
    require([path.relative_to(bundle) for path in bundle.rglob("*.html")] == [Path(PAGE)],
            "Expected exactly one private page")
    require(hashlib.sha256((bundle / PAGE).read_bytes()).hexdigest() == DIGEST, "Wrong HTML")


def stage(repo, destination):
    encoded = destination.parent / "private.page"
    try:
        require(encoded.stat().st_size == 445448, "Missing sample parts")
        page = gzip.decompress(base64.b64decode(encoded.read_bytes(), validate=True))
        require(hashlib.sha256(page).hexdigest() == DIGEST, "Wrong page")
    finally:
        encoded.unlink(missing_ok=True)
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
    print("New local staging folder:", destination.name)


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
                print("PASS: isolated launch; original UI, read-only input and 8/8 preservation checks; no bridge")
                return
            time.sleep(1)
        raise RuntimeError("No verified UI on simulator")
    finally:
        sim("shutdown", phone, timeout=180)


def verify_internal_export(options, team, profile_names):
    require(options.get("method") == "app-store-connect" and options.get("destination") == "export",
            "Internal export only")
    require(options.get("testFlightInternalTestingOnly") is True and
            options.get("manageAppVersionAndBuildNumber") is False, "Not internal-only")
    require(team and options.get("teamID") == team and options.get("signingStyle") == "manual"
            and options.get("signingCertificate") == "Apple Distribution", "Signing scope")
    require(set(profile_names) == {APP, APP + ".control"} and len(set(profile_names.values())) == 2
            and all(profile_names.values()) and options.get("provisioningProfiles") == profile_names,
            "Unexpected or reused profile")


def verify_isolated_profile(profile, identifier, team, now):
    require(identifier in (APP, APP + ".control") and team and profile.get("TeamIdentifier") == [team],
            "Wrong app or team")
    require(profile.get("ExpirationDate") and profile["ExpirationDate"] > now and
            not {"ProvisionedDevices", "ProvisionsAllDevices"}.intersection(profile), "Invalid distribution profile")
    grants = profile["Entitlements"]
    require(grants.get("application-identifier") == team + "." + identifier and
            grants.get("com.apple.developer.team-identifier") == team and
            grants.get("beta-reports-active") is True and grants.get("get-task-allow") is False,
            "Incorrect identity or build type")
    require(not any(key in grants for key in ("com.apple.security.application-groups",
                                            "com.apple.developer.associated-domains",
                                            "com.apple.developer.icloud-container-identifiers",
                                            "com.apple.developer.applesignin",
                                            "com.apple.developer.devicecheck.appattest-environment")),
            "Unexpected shared or online service")


PROFILE_NAMES = {APP: "Phrabit Device Check 0C618A72", APP + ".control": "Phrabit Device Check Control 0C618A72"}


def protected_run(*command, purpose, cwd=None, input_bytes=None):
    result = subprocess.run(command, input=input_bytes, cwd=cwd, capture_output=True, timeout=900)
    if result.returncode and command[0] == "xcodebuild":
        diagnostic = (result.stdout + result.stderr).lower()
        categories = (b"conflicting provisioning settings", b"provisioning profile", b"signing certificate",
                      b"requires a development team", b"code signing", b"errsecinternalcomponent", b"entitlements",
                      b"resolve package", b"swiftcompile", b"validateembeddedbinary", b"no space left")
        summary = ", ".join(item.decode() for item in categories if item in diagnostic)
        raise ValueError(f"{purpose} ({result.returncode}): {summary or 'unclassified'}")
    require(result.returncode == 0, purpose)
    return result.stdout


def profiles(root, names=PROFILE_NAMES):
    script = """
const {sign} = require('node:crypto');
const {writeFileSync} = require('node:fs');
const values = JSON.parse(require('node:fs').readFileSync(0, 'utf8'));
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const issued = Math.floor(Date.now() / 1000);
const endpoints = values.names.map(name => '/v1/profiles?' + new URLSearchParams({'filter[name]':name}));
const message = encode({alg:'ES256', kid:values.key, typ:'JWT'}) + '.' +
    encode({iss:values.issuer, iat:issued, exp:issued+180, aud:'appstoreconnect-v1',
            scope:endpoints.map(path=>'GET '+path)});
const signature = sign('sha256',Buffer.from(message),
    {key:Buffer.from(values.private,'base64'),dsaEncoding:'ieee-p1363'});
async function readProfile(path,index) {
    const response = await fetch('https://api.appstoreconnect.apple.com'+path,{
        headers:{Authorization:'Bearer '+message+'.'+signature.toString('base64url')},
        redirect:'error', signal:AbortSignal.timeout(30000)});
    if (!response.ok) throw Error('Read failed');
    const {data} = await response.json();
    const profile = data[0]?.attributes;
    if (data.length!==1 || profile.name!==values.names[index] || profile.profileState!=='ACTIVE' ||
        profile.profileType!=='IOS_APP_STORE') throw Error('Wrong profile');
    writeFileSync(index+'.mobileprovision',Buffer.from(profile.profileContent,'base64'),{flag:'wx',mode:0o600});
}
Promise.all(endpoints.map(readProfile)).catch(()=>{process.exitCode=1});
"""
    values = {"names": list(names.values()), "key": os.environ.pop("ASC_KEY_ID"),
              "issuer": os.environ.pop("ASC_ISSUER_ID"), "private": os.environ.pop("ASC_PRIVATE_KEY_BASE64")}
    protected_run("node", "-e", script, cwd=root, input_bytes=json.dumps(values).encode(),
                  purpose="Could not read the two isolated distribution profiles")


def verify_signed(bundle, team, assignments):
    verify_bundle(bundle, signed=True)
    protected_run("codesign", "--verify", "--deep", "--strict", bundle, purpose="Invalid signature")
    for identifier, item in ((APP, bundle), (APP + ".control", bundle / "PlugIns/PhrabitCaptureControl.appex")):
        profile = plistlib.loads(protected_run("security", "cms", "-D", "-i", item / "embedded.mobileprovision",
                                              purpose="Missing embedded profile"))
        verify_isolated_profile(profile, identifier, team, datetime.now(timezone.utc).replace(tzinfo=None))
        require(profile["UUID"] == assignments[identifier], "Unexpected embedded profile")
        with tempfile.TemporaryDirectory() as temp:
            signed = Path(temp) / "signed.plist"
            protected_run("codesign", "-d", "--xml", "--entitlements", signed, item, purpose="Missing signed identity")
            grants = plistlib.loads(signed.read_bytes())
        identity = team + "." + identifier
        require(grants.get("application-identifier") == identity
                and grants.get("com.apple.developer.team-identifier") == team
                and grants.get("get-task-allow") is not True
                and set(grants.get("keychain-access-groups", [])) <= {identity}
                and set(grants) <= {"application-identifier", "com.apple.developer.team-identifier",
                                    "get-task-allow", "keychain-access-groups", "beta-reports-active"},
                "Unexpected signed services")


def effective_settings(root, team, assignments, *, extra=None):
    errors = set()
    for identifier, target in ((APP, "PhrabitCapture"), (APP + ".control", "PhrabitCaptureControl")):
        entries = json.loads(protected_run("xcodebuild", "-project", "PhrabitCapture.xcodeproj", "-target", target,
                                           "-configuration", "Release", "-sdk", "iphoneos", "-showBuildSettings",
                                           "-json", cwd=root, purpose="Cannot resolve device settings"))
        selected, = [entry["buildSettings"] for entry in entries if entry["target"] == target]
        expected = {"CODE_SIGN_STYLE": "Manual", "CODE_SIGN_IDENTITY": "Apple Distribution",
                    "PRODUCT_BUNDLE_IDENTIFIER": identifier, "DEVELOPMENT_TEAM": team,
                    "PROVISIONING_PROFILE_SPECIFIER": assignments[identifier]}
        errors.update(target + ":" + key for key, value in expected.items() if selected.get(key) != value)
        if extra is not None:
            errors.update(target + ":" + key for key, value in extra[identifier].items()
                          if selected.get(key, "") != value)
    return sorted(errors)


def prepare_signing(root, team, assignments, *, rehearsal=False):
    require(set(assignments) == set(PROFILE_NAMES) and len(set(assignments.values())) == 2, "Profile pairing")
    spec = root / "guest-tabs.yml"
    original = spec.read_text()
    base = ["CODE_SIGN_STYLE: Manual", "DEVELOPMENT_TEAM: " + team, "CODE_SIGN_IDENTITY: Apple Distribution"]

    def generate(pin_targets):
        distribution = base + ['"CODE_SIGN_IDENTITY[sdk=iphoneos*]": Apple Distribution'] if pin_targets else base
        contents = substitute(original, "    CODE_SIGNING_ALLOWED: NO\n    CODE_SIGNING_REQUIRED: NO\n",
                              "".join("    " + setting + "\n" for setting in distribution))
        for identifier, uuid in assignments.items():
            line = "        PRODUCT_BUNDLE_IDENTIFIER: " + identifier + "\n"
            settings = ["PROVISIONING_PROFILE_SPECIFIER: " + uuid]
            if pin_targets:
                settings.extend(distribution)
            contents = substitute(contents, line, line + "".join("        " + setting + "\n" for setting in settings))
        spec.write_text(contents)
        protected_run("xcodegen", "generate", "--spec", spec, cwd=root, purpose="Project preparation failed")
        return effective_settings(root, team, assignments)

    if rehearsal:
        require(os.getenv("GITHUB_JOB") == "verify" and team == "SYNTHETIC0", "Unsigned checks only")
        print("Previous device setting mismatches:", generate(False))
    errors = generate(True)
    require(not errors, "Unexpected device settings: " + ", ".join(errors))
    print("PASS: manual distribution identity and separate profiles resolved for both targets")


def export_internal(root, folder, team, assignments):
    prepare_signing(root, team, assignments)
    archive_internal(root, folder, team, assignments, verify_signed, root.parent / "isolated-check.ipa")


def archive_internal(root, folder, team, assignments, check_bundle, target):
    archive = folder / "Device.xcarchive"
    protected_run("xcodebuild", "-quiet", "-project", "PhrabitCapture.xcodeproj", "-scheme", "PhrabitCapture",
                  "-configuration", "Release", "-destination", "generic/platform=iOS", "-archivePath", archive,
                  "-derivedDataPath", folder / "DerivedData", "OTHER_CODE_SIGN_FLAGS=--keychain " + str(folder / "check.keychain-db"),
                  "archive", cwd=root, purpose="Isolated archive failed")
    check_bundle(archive / "Products/Applications/PhrabitCapture.app", team, assignments)
    options = dict(method="app-store-connect", destination="export", teamID=team, signingStyle="manual",
                   signingCertificate="Apple Distribution", provisioningProfiles=assignments,
                   testFlightInternalTestingOnly=True, manageAppVersionAndBuildNumber=False, uploadSymbols=False)
    verify_internal_export(options, team, assignments)
    config = folder / "options.plist"
    config.write_bytes(plistlib.dumps(options))
    exported = folder / "internal"
    protected_run("xcodebuild", "-exportArchive", "-archivePath", archive, "-exportPath", exported,
                  "-exportOptionsPlist", config, cwd=root, purpose="Internal-only export failed")
    package, = exported.glob("*.ipa")
    extracted = folder / "check"
    protected_run("ditto", "-x", "-k", package, extracted, purpose="Invalid internal package")
    app, = (extracted / "Payload").iterdir()
    require(app.name == "PhrabitCapture.app", "Wrong package")
    check_bundle(app, team, assignments)
    require(not target.exists(), "Package already exists")
    package.rename(target)
    target.with_suffix(".sha256").write_text(hashlib.sha256(target.read_bytes()).hexdigest())


def sign(root):
    team = os.environ.pop("APPLE_TEAM_ID")
    require(re.fullmatch("[A-Z0-9]{10}", team), "Invalid team")
    require(hashlib.sha256((root / PAGE).read_bytes()).hexdigest() == DIGEST, "Sample changed")
    with_identity(root, team, PROFILE_NAMES, verify_isolated_profile, export_internal)
    print("PASS: isolated app and control signed for internal testing only")


def with_identity(root, team, names, check_profile, export):
    password = os.environ.pop("IOS_SIGNING_CERTIFICATE_PASSWORD")
    certificate = base64.b64decode(os.environ.pop("IOS_SIGNING_CERTIFICATE_BASE64"), validate=True)
    with tempfile.TemporaryDirectory(dir=root.parent) as temp, ExitStack() as cleanup:
        folder = Path(temp)
        cert = folder / "distribution.p12"
        cert.write_bytes(certificate)
        assignments = {}
        for index, identifier in enumerate(names):
            path = root.parent / (str(index) + ".mobileprovision")
            profile = plistlib.loads(protected_run("security", "cms", "-D", "-i", path, purpose="Profile decode"))
            check_profile(profile, identifier, team, datetime.now(timezone.utc).replace(tzinfo=None))
            uuid = profile["UUID"]
            require(profile["Name"] == names[identifier] and re.fullmatch("[a-fA-F0-9-]{36}", uuid),
                    "Wrong provisioning profile")
            assignments[identifier] = uuid
            for base in ("Library/MobileDevice", "Library/Developer/Xcode/UserData"):
                destination = Path.home() / base / "Provisioning Profiles" / (uuid + ".mobileprovision")
                destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                with destination.open("xb") as output:
                    cleanup.callback(destination.unlink, missing_ok=True)
                    output.write(path.read_bytes())
        previous = re.findall(r'"([^"]+)"', protected_run("security", "list-keychains", "-d", "user",
                                                           purpose="Keychain list").decode())
        require(previous, "No user keychain")
        keychain = folder / "check.keychain-db"
        unlock = secrets.token_urlsafe(32)
        protected_run("security", "create-keychain", "-p", unlock, keychain, purpose="Create keychain")
        cleanup.callback(protected_run, "security", "delete-keychain", keychain, purpose="Keychain cleanup")
        cleanup.callback(protected_run, "security", "list-keychains", "-d", "user", "-s", *previous, purpose="Restore")
        protected_run("security", "set-keychain-settings", "-lut", "2280", keychain, purpose="Temporary keychain lifetime")
        protected_run("security", "unlock-keychain", "-p", unlock, keychain, purpose="Unlock keychain")
        protected_run("security", "import", cert, "-P", password, "-k", keychain, "-T", "/usr/bin/codesign",
                      "-T", "/usr/bin/security", purpose="Certificate import")
        protected_run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-k", unlock,
                      keychain, purpose="Signing permissions")
        protected_run("security", "list-keychains", "-d", "user", "-s", keychain, *previous, purpose="Search list")
        identities = protected_run("security", "find-identity", "-v", "-p", "codesigning", keychain,
                                   purpose="Cannot inspect temporary signing identity")
        require(b"1 valid identities found" in identities and b"Apple Distribution:" in identities,
                "Expected one distribution identity")
        export(root, folder, team, assignments)


if __name__ == "__main__":
    os.umask(0o077)
    require(os.getenv("GITHUB_REPOSITORY") == "renponpon/phrabit-ios-prototype" and
            os.getenv("GITHUB_REF") == "refs/heads/main" and os.getenv("GITHUB_EVENT_NAME") == "workflow_dispatch" and
            os.getenv("GITHUB_RUN_ATTEMPT") == "1", "Not a first manual main build")
    root = Path(os.environ["RUNNER_TEMP"]) / "PhrabitCapture"
    if sys.argv[1:] in (["profiles"], ["sign"], ["upload"]):
        require(sys.platform == "darwin" and os.getenv("GITHUB_JOB") == "owner"
                and os.getenv("GITHUB_ACTOR") == "renponpon", "Owner approval required")
        if sys.argv[1] == "profiles":
            profiles(root.parent)
        elif sys.argv[1] == "sign":
            sign(root)
        else:
            package = root.parent / "isolated-check.ipa"
            runpy.run_path(str(HERE / "account_distribution.py"))["upload"](package)
    elif sys.argv[1:] == ["stage"]:
        stage(HERE.parent, root)
    elif sys.argv[1:] == ["boot"]:
        prepare_phone(root.parent)
    elif sys.argv[1:] == ["verify"]:
        verify_bundle(root.parent / "Device/Build/Products/Release-iphoneos/PhrabitCapture.app")
        print("PASS: unsigned app and control, separate identifiers, no login routes, no configured hosts")
        prepare_signing(root, "SYNTHETIC0", {APP: "10000000-0000-0000-0000-000000000000",
                                            APP + ".control": "20000000-0000-0000-0000-000000000000"}, rehearsal=True)
    elif sys.argv[1:] == ["launch"]:
        product = root.parent / "Simulator/Build/Products/Release-iphonesimulator/PhrabitCapture.app"
        verify_bundle(product)
        simulator(product, root.parent)
    else:
        raise SystemExit("Unsupported step")
