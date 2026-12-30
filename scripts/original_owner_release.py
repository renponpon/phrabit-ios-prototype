import hashlib
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isolated_device as device
import original_owner_unsigned as source
from original_owner_unsigned import require, replace


REPO = "renponpon/phrabit-ios-prototype"
APP = "com.phrabit.check0c618a72"
CONTROL = APP + ".control"
NAMES = {APP: "Phrabit Device Check Attest 0C618A72", CONTROL: "Phrabit Device Check Control 0C618A72"}
PROFILES = {APP: "1c8361c2ab3a207df8bc9c2915f9f2022cec16805d70d1ec9605f695af420ce7",
            CONTROL: "9416b815beb92e86a4fd76faccd8aea3982ac85e6e89579c93f475c8800050dd"}
ORIGINS = "d7a1e17eef5f0a81532428d9a0f41745f62d09b947d6d2897a33b4ac1ade438d"
ATTEST = "com.apple.developer.devicecheck.appattest-environment"
CHECK_STEP = "Rehearse owner distribution policy without signing"
ROOT = Path("native/ios/PhrabitCapture")
FAKE_TEAM = "SYNTHETIC0"
FAKE_IDS = {APP: "10000000-0000-0000-0000-000000000000", CONTROL: "20000000-0000-0000-0000-000000000000"}
require(APP == device.APP == source.OWNER and source.BUILD == "43.9", "Not owner 43.9")


def check_run(run, jobs, head, now):
    require(re.fullmatch("[0-9a-f]{40}", head) and run["head_sha"] == head and run["head_branch"] == "main"
            and run["head_repository"]["full_name"] == REPO and run["head_repository"]["private"] is False
            and run["event"] == "workflow_dispatch" and run["workflow_id"] == 465684822
            and run["path"] == ".github/workflows/original-owner-unsigned.yml"
            and run["actor"]["login"] == run["triggering_actor"]["login"] == "renponpon"
            and run["status"] == "completed" and run["conclusion"] == "success", "Unverified unsigned run")
    require(jobs["total_count"] == len(jobs["jobs"]) == 1, "Unexpected jobs")
    job = jobs["jobs"][0]
    require(job["name"] == "verify" and job["head_sha"] == head and job["labels"] == ["xcode-27"]
            and job["run_id"] == run["id"] and job["run_attempt"] == run["run_attempt"]
            and job["conclusion"] == "success", "Wrong Mac build")
    steps = [step["name"] for step in job["steps"] if step["conclusion"] == "success"]
    require(steps.count("Test single-use voice preparation without a network or account") ==
            steps.count("Test delayed one-use lesson handoff without signing") ==
            steps.count("Test login routing without accounts or network") ==
            steps.count("Check translation readiness and failures without calling a translator") ==
            steps.count("Test core and device checks, build unsigned diagnostic candidate only") ==
            steps.count(CHECK_STEP) == 1,
            "Missing unsigned or distribution checks")
    age = now - datetime.fromisoformat(job["completed_at"].replace("Z", "+00:00"))
    require(timedelta() <= age <= timedelta(hours=72), "Recheck this revision")


def check_evidence():
    number = os.environ["VERIFIED_RUN"]
    require(re.fullmatch("[1-9][0-9]{0,19}", number), "Run ID required")
    path = f"repos/{REPO}/actions/runs/{number}"

    def read(route):
        return json.loads(subprocess.check_output(["gh", "api", "--hostname", "github.com", route], timeout=30))

    run = read(path)
    require(run["id"] == int(number) and type(run["run_attempt"]) is int, "Unexpected response")
    repo = read("repos/" + REPO)
    require(repo["id"] == 1457636681 and repo["visibility"] == "public" and repo["private"] is False
            and read("repos/" + REPO + "/branches/main")["commit"]["sha"] == os.environ["GITHUB_SHA"],
            "Repository or main changed")
    jobs = read(path + "/attempts/" + str(run["run_attempt"]) + "/jobs")
    check_run(run, jobs, os.environ["GITHUB_SHA"], datetime.now(timezone.utc))


def origins(raw):
    values = json.loads(raw)
    canonical = json.dumps(values, sort_keys=True, separators=(",", ":")).encode()
    require(hashlib.sha256(canonical).hexdigest() == ORIGINS, "Unreviewed owner endpoints")
    return {"PhrabitTabsOrigin": values["preview"], "PhrabitGuestAPIOrigin": values["preview"],
            "PhrabitTabsAuthOrigin": values["auth"], "PhrabitTextPilotHost": ""}


def configure(files, settings):
    preview = settings["PhrabitTabsOrigin"].removeprefix("https://")
    login = settings["PhrabitTabsAuthOrigin"].removeprefix("https://")
    for name in ("guest-tabs.yml", "GuestBeta/GuestTabsConfiguration.swift", "OriginalInput/OwnerAccess.swift"):
        text = files[name].decode("utf8").replace("\r\n", "\n")
        if name == "GuestBeta/GuestTabsConfiguration.swift":
            text = replace(text, 'suffix: ".vercel.app.invalid"', 'suffix: ".vercel.app"', 2)
            text = replace(text, 'suffix: ".supabase.co.invalid"', 'suffix: ".supabase.co"')
        if name != "OriginalInput/OwnerAccess.swift":
            text = replace(text, source.LOGIN_HOST, login)
        if name != "GuestBeta/GuestTabsConfiguration.swift":
            text = replace(text, source.PREVIEW_HOST, preview, 2 if name == "guest-tabs.yml" else 1)
        require(".invalid" not in text, "Incomplete substitution")
        files[name] = text.encode("utf8")


def check_profile(profile, identifier, team, now):
    require(identifier in NAMES and profile["Name"] == NAMES[identifier] and profile["TeamIdentifier"] == [team]
            and profile["ExpirationDate"] > now and not {"ProvisionedDevices", "ProvisionsAllDevices"}.intersection(profile)
            and len(profile["DeveloperCertificates"]) == 1, "Invalid distribution profile")
    grants = profile["Entitlements"]
    require(grants.get("application-identifier") == team + "." + identifier
            and grants.get("com.apple.developer.team-identifier") == team
            and grants.get("get-task-allow") is False and grants.get("beta-reports-active") is True
            and not {"com.apple.security.application-groups", "com.apple.developer.icloud-container-identifiers",
                     "com.apple.developer.associated-domains", "com.apple.developer.applesignin"}.intersection(grants),
            "Unapproved profile grants")
    if identifier == CONTROL:
        require(ATTEST not in grants, "Control must not attest")
    else:
        allowed = grants.get(ATTEST)
        require(allowed == "production" or isinstance(allowed, list) and "production" in allowed
                and set(allowed) <= {"development", "production"}, "Missing distribution App Attest")


def check_grants(grants, identifier, team):
    identity = team + "." + identifier
    allowed = {"application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
               "keychain-access-groups", "beta-reports-active"}
    if identifier == APP:
        require(grants.get(ATTEST) == "production", "App Attest not enabled for distribution")
        allowed.add(ATTEST)
    require(identifier in NAMES and set(grants) <= allowed and grants.get("application-identifier") == identity
            and grants.get("com.apple.developer.team-identifier") == team and grants.get("get-task-allow", False) is False
            and set(grants.get("keychain-access-groups", [])) <= {identity}, "Wrong signed identity or sharing")


def export_inputs(root, build):
    entries = {}
    for path in root.rglob("*"):
        require(not path.is_symlink(), "Unexpected link in owner inputs")
        if not path.is_file():
            continue
        name = path.relative_to(root).as_posix()
        if name.startswith(("Core/Tests/", "GuestAttest/Tests/")):
            continue
        data = path.read_bytes()
        if not name.endswith(".png"):
            data = data.replace(b"\r\n", b"\n")
        if name in {"guest-tabs.yml", "GuestBeta/GuestTabsConfiguration.swift",
                    "OriginalInput/OwnerAccess.swift", "OriginalInput/OwnerDeviceSetup.swift", "OriginalInput/OwnerTerra.swift"}:
            data = data.replace(build.encode(), b"{build}")
        entries[name] = hashlib.sha256(data).hexdigest()
    return hashlib.sha256(json.dumps(entries, sort_keys=True).encode()).hexdigest()


REHEARSAL_INPUTS = "3d57929dc4aebe37f5cc3d18f5d395386ac983fdf898686eb7ba7befab2864c0"
REVIEWED_INPUTS = "3d57929dc4aebe37f5cc3d18f5d395386ac983fdf898686eb7ba7befab2864c0"


def check_export_inputs(root):
    require(APP == "com.phrabit.check0c618a72" and CONTROL == APP + ".control"
            and export_inputs(root, source.BUILD) == REHEARSAL_INPUTS,
            "Review owner encryption, dependencies and distribution before declaring an exemption")


def check_export_info(identifier, info):
    key = "ITSAppUsesNonExemptEncryption"
    require(identifier in NAMES and "ITSEncryptionExportComplianceCode" not in info
            and (info.get(key) is False if identifier == APP else key not in info),
            "Wrong owner export declaration")


def project_lock(root):
    return root / "PhrabitCapture.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"


def check_dependencies(root):
    def pins(path):
        data = json.loads(path.read_bytes())["pins"]
        require(len(data) == 7 and len({item["identity"] for item in data}) == 7, "Unexpected dependency set")
        return sorted(data, key=lambda item: item["identity"])

    resolved = pins(project_lock(root))
    require(resolved == pins(root / "Core/Package.resolved") and
            hashlib.sha256(json.dumps(resolved, sort_keys=True).encode()).hexdigest() ==
            "e4cd3a58d52aba7d2fd69ecab1dc05ab161087e1ba7461e70cab59facf5a16f0",
            "Resolved dependencies changed; review export declaration")


def check_manifest(text):
    main, control = text.split("\n  PhrabitCaptureControl:\n")
    require("ITSAppUsesNonExemptEncryption" not in text and "ITSEncryptionExportComplianceCode" not in text,
            "Unexpected preconfigured declaration")
    require(text.count(APP) == 3 and text.count("PRODUCT_BUNDLE_IDENTIFIER:") == 2
            and main.count("PRODUCT_BUNDLE_IDENTIFIER: " + APP + "\n") == 1
            and control.count("PRODUCT_BUNDLE_IDENTIFIER: " + CONTROL + "\n") == 1
            and text.count("CFBundleDisplayName: 検証専用\n") == 2 and 'MARKETING_VERSION: "1.0"' in main
            and 'CURRENT_PROJECT_VERSION: "43.9"' in main and 'PhrabitOriginalBuild: "43.9"' in main
            and main.count(ATTEST) == 1 and ATTEST + ": production\n" in main and ATTEST not in control
            and "entitlements:" not in control and 'PhrabitTextPilotHost: ""' in main
            and "DEVELOPMENT_TEAM" not in text and "PROVISIONING_PROFILE" not in text
            and "CODE_SIGN_STYLE" not in text and "CODE_SIGN_IDENTITY" not in text, "Unapproved source manifest")


def manual_settings(text, team, assignments, *, rehearsal):
    check_manifest(text)
    require(set(assignments) == set(NAMES) and len(set(assignments.values())) == 2
            and all(re.fullmatch(r"[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}", uuid)
                    for uuid in assignments.values()), "Invalid profile pairing")
    if rehearsal:
        require(team == FAKE_TEAM and assignments == FAKE_IDS, "Synthetic identities only")
    else:
        require(hashlib.sha256(team.encode()).hexdigest() == "0201793301ff779eac79ab57ae9d8fbc65acbee8df2c2e5816a5e982858499c5"
                and not set(FAKE_IDS.values()).intersection(assignments.values()), "Wrong distribution team")
    unsigned = '    CODE_SIGNING_ALLOWED: "NO"\n    CODE_SIGNING_REQUIRED: "NO"\n'
    settings = ["CODE_SIGN_STYLE: Manual", "DEVELOPMENT_TEAM: " + team, "CODE_SIGN_IDENTITY: Apple Distribution",
                '"CODE_SIGN_IDENTITY[sdk=iphoneos*]": Apple Distribution']
    text = replace(text, unsigned, (unsigned if rehearsal else "") + "".join("    " + line + "\n" for line in settings))
    marker = '        PhrabitTextPilotHost: ""\n'
    text = replace(text, marker, marker + "        ITSAppUsesNonExemptEncryption: false\n")
    for identifier, uuid in assignments.items():
        line = "        PRODUCT_BUNDLE_IDENTIFIER: " + identifier + "\n"
        values = settings + ["PROVISIONING_PROFILE_SPECIFIER: " + uuid]
        text = replace(text, line, line + "".join("        " + value + "\n" for value in values))
    return text


def prepare(root, team, assignments, *, rehearsal):
    if rehearsal:
        check_export_inputs(root)
    spec = root / "guest-tabs.yml"
    spec.write_text(manual_settings(spec.read_text(), team, assignments, rehearsal=rehearsal))
    device.protected_run("xcodegen", "generate", "--spec", spec, cwd=root, purpose="Project generation failed")
    for identifier, name in [(APP, "App-Info.plist"), (CONTROL, "Control-Info.plist")]:
        check_export_info(identifier, plistlib.loads((root / "Generated" / name).read_bytes()))
    lock = project_lock(root)
    lock.parent.mkdir(parents=True, exist_ok=True)
    lock.write_bytes((root / "Core/Package.resolved").read_bytes())
    grants = plistlib.loads((root / "Generated/GuestTabs.entitlements").read_bytes())
    require(grants == {ATTEST: "production"}, "Unexpected generated grants")
    common = {"CURRENT_PROJECT_VERSION": "43.9", "MARKETING_VERSION": "1.0",
              "CODE_SIGNING_ALLOWED": "NO" if rehearsal else "YES"}
    expected = {APP: {**common, "CODE_SIGN_ENTITLEMENTS": "Generated/GuestTabs.entitlements"},
                CONTROL: {**common, "CODE_SIGN_ENTITLEMENTS": "", "APPLICATION_EXTENSION_API_ONLY": "YES"}}
    errors = device.effective_settings(root, team, assignments, extra=expected)
    require(not errors, "Unexpected Xcode values: " + ", ".join(errors))
    check_dependencies(root)


def check_signed(bundle, team, assignments, settings):
    device.protected_run("codesign", "--verify", "--deep", "--strict", bundle, purpose="Invalid signature")
    plugins = list((bundle / "PlugIns").iterdir())
    require(len(plugins) == 1 and plugins[0].name == "PhrabitCaptureControl.appex"
            and not list(bundle.rglob("*.html")), "Unexpected embedded app or sample")
    for identifier, item in ((APP, bundle), (CONTROL, plugins[0])):
        info = plistlib.loads((item / "Info.plist").read_bytes())
        check_export_info(identifier, info)
        require(info["CFBundleIdentifier"] == identifier and info["CFBundleDisplayName"] == "検証専用"
                and info["CFBundleVersion"] == "43.9" and info["CFBundleShortVersionString"] == "1.0", "Wrong app")
        if identifier == APP:
            require(info["PhrabitOriginalBuild"] == "43.9" and all(info.get(key) == value for key, value in settings.items())
                    and [scheme for entry in info["CFBundleURLTypes"] for scheme in entry["CFBundleURLSchemes"]] == [APP],
                    "Wrong protected connection or callback")
        else:
            require(info["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension"
                    and not set(settings).intersection(info), "Wrong control")
        path = item / "embedded.mobileprovision"
        require(hashlib.sha256(path.read_bytes()).hexdigest() == PROFILES[identifier], "Profile changed")
        profile = plistlib.loads(device.protected_run("security", "cms", "-D", "-i", path, purpose="Profile decode"))
        check_profile(profile, identifier, team, datetime.now(timezone.utc).replace(tzinfo=None))
        require(profile["UUID"] == assignments[identifier], "Embedded profile mismatch")
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "grants.plist"
            device.protected_run("codesign", "-d", "--xml", "--entitlements", output, item, purpose="Read signed grants")
            check_grants(plistlib.loads(output.read_bytes()), identifier, team)


def sign_owner(destination):
    require(REHEARSAL_INPUTS == REVIEWED_INPUTS, "Signing requires reviewed encryption, dependencies and audience")
    settings = origins(os.environ.pop("PB_ORIGINAL_431_ORIGINS"))
    team = os.environ.pop("APPLE_TEAM_ID")
    root = destination / ROOT
    check_export_inputs(root)
    for index, identifier in enumerate(NAMES):
        profile = root.parent / f"{index}.mobileprovision"
        require(hashlib.sha256(profile.read_bytes()).hexdigest() == PROFILES[identifier], "Unreviewed profile")
    files = {name: (root / name).read_bytes() for name in
             ("guest-tabs.yml", "GuestBeta/GuestTabsConfiguration.swift", "OriginalInput/OwnerAccess.swift")}
    configure(files, settings)
    for name, data in files.items():
        (root / name).write_bytes(data)

    def export(project, folder, identity, assignments):
        prepare(project, identity, assignments, rehearsal=False)

        def verify(bundle, expected_team, expected_profiles):
            check_dependencies(project)
            check_signed(bundle, expected_team, expected_profiles, settings)

        device.archive_internal(project, folder, identity, assignments, verify, destination / "owner-43.9.ipa")

    device.with_identity(root, team, NAMES, check_profile, export)


def check_package(package):
    record = package.with_suffix(".sha256")
    require(package.is_file() and not package.is_symlink() and record.is_file() and not record.is_symlink()
            and hashlib.sha256(package.read_bytes()).hexdigest() == record.read_text(), "Changed package")
    main = "Payload/PhrabitCapture.app/"
    control = main + "PlugIns/PhrabitCaptureControl.appex/"
    with ZipFile(package) as archive:
        paths = archive.namelist()
        require(len(paths) == len(set(paths)) and all(not name.startswith("/") and ".." not in name.split("/")
                and "\\" not in name and not name.lower().endswith(".html") for name in paths), "Invalid package paths")
        require(all(not name.startswith("Payload/") or name == "Payload/" or name.startswith(main) for name in paths)
                and all(not name.startswith(main + "PlugIns/") or name == main + "PlugIns/" or name.startswith(control)
                        for name in paths), "Unexpected package targets")
        for identifier, prefix in [(APP, main), (CONTROL, control)]:
            info = plistlib.loads(archive.read(prefix + "Info.plist"))
            check_export_info(identifier, info)
            require(info["CFBundleIdentifier"] == identifier and info["CFBundleDisplayName"] == "検証専用"
                    and info["CFBundleVersion"] == "43.9" and info["CFBundleShortVersionString"] == "1.0",
                    "Wrong build or bundle")
            require(hashlib.sha256(archive.read(prefix + "embedded.mobileprovision")).hexdigest() == PROFILES[identifier],
                    "Unreviewed distribution profile")
            if identifier == APP:
                require(info.get("PhrabitOriginalBuild") == "43.9", "Wrong original build")


def submit(destination):
    from account_distribution import upload

    package = destination / "owner-43.9.ipa"
    check_package(package)
    device.protected_run("node", Path(__file__).with_name("owner_internal.mjs"), purpose="Audience or build changed")
    with (destination / "submission-attempt").open("xb"):
        upload(package)


def main():
    os.umask(0o077)
    require(os.getenv("GITHUB_ACTIONS") == "true" and os.getenv("GITHUB_REPOSITORY") == REPO
            and os.getenv("GITHUB_REF") == "refs/heads/main"
            and os.getenv("GITHUB_EVENT_NAME") == "workflow_dispatch", "Manual main only")
    if sys.argv[1:] == ["rehearse"]:
        require(os.getenv("GITHUB_JOB") == "verify" and sys.platform == "darwin"
                and not any(name.startswith(("ASC_", "IOS_SIGNING_", "APPLE_TEAM_ID", "PB_ORIGINAL_"))
                            for name in os.environ), "No credentials permitted")
        with tempfile.TemporaryDirectory(dir=os.environ["RUNNER_TEMP"]) as folder:
            staging = Path(folder) / "source"
            source.prepare(Path.cwd(), staging)
            prepare(staging / ROOT, FAKE_TEAM, FAKE_IDS, rehearsal=True)
        print("PASS: synthetic app and control settings, App Attest on app only, no signing")
        return
    require(REHEARSAL_INPUTS == REVIEWED_INPUTS, "Unsigned rehearsal only; review required")
    require(os.getenv("GITHUB_WORKFLOW_REF") == REPO + "/.github/workflows/original-owner-signing.yml@refs/heads/main"
            and os.getenv("GITHUB_ACTOR") == os.getenv("GITHUB_TRIGGERING_ACTOR") == "renponpon"
            and os.getenv("GITHUB_RUN_ATTEMPT") == "1" and os.environ["GITHUB_SHA"] == os.environ["REVIEWED_HEAD"],
            "Separate owner workflow required")
    if sys.argv[1:] == ["evidence"] and os.getenv("GITHUB_JOB") in ("evidence", "owner"):
        check_evidence()
        return
    require(sys.platform == "darwin" and os.getenv("GITHUB_JOB") == "owner", "Owner approval required")
    destination = Path(os.environ["RUNNER_TEMP"]) / "owner-43.9"
    if sys.argv[1:] == ["stage"]:
        source.prepare(Path.cwd(), destination)
    elif sys.argv[1:] == ["profiles"]:
        device.profiles((destination / ROOT).parent, NAMES)
    elif sys.argv[1:] == ["sign"]:
        sign_owner(destination)
    elif sys.argv[1:] == ["submit"]:
        submit(destination)
    else:
        raise SystemExit("Unsupported operation")


if __name__ == "__main__":
    main()
