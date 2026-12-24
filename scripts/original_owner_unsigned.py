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
BUILD = "43.1"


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


def sources(repo):
    roots = ("GuestBeta/", "Control/", "Shared/", "Core/", "GuestAttest/", "App/Assets.xcassets/")
    helpers = {"App/CaptureBrowserLogin.swift", "App/AudioRecorder.swift", "App/CaptureM4AEncoder.swift"}
    files = {path: data for path, data in snapshot(repo, BASE, "PhrabitCapture").items()
             if path.startswith(roots) or path in helpers}
    update = snapshot(repo, UPDATE, "OriginalUpdate")
    require(len(update) == 14, "Original update")
    files.update(update)
    files["guest-tabs.yml"] = project(files["guest-tabs.yml"].decode()).encode()
    setup = Path(__file__).with_name("OwnerDeviceSetup.swift").read_bytes()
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


def prepare(repo, destination):
    files = sources(repo)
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
            for key in ("PhrabitTabsOrigin", "PhrabitGuestAPIOrigin", "PhrabitTabsAuthOrigin", "PhrabitTextPilotHost"):
                require(info.get(key, "") == "", "Unexpected connection")
        else:
            require(info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension", "Control type")
    require(not list(bundle.rglob("*.html")), "Unexpected HTML")


if __name__ == "__main__":
    require(len(sys.argv) == 3, "Expected stage or verify and path")
    if sys.argv[1] == "stage":
        prepare(Path.cwd(), Path(sys.argv[2]))
    else:
        require(sys.argv[1] == "verify", "Unknown operation")
        verify(Path(sys.argv[2]))
