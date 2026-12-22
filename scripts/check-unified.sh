set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(node scripts/prepare-unified.mjs --sync-only)"
cd "$stage/TextPilot"
test -s OriginalAccountBridge.swift
grep -Fq 'name: "phrabitApp"' OriginalAccountBridge.swift
grep -Fq 'name: "phrabitIntegrated"' IntegratedBridge.swift
grep -Fq 'data.count == 3' OriginalAccountBridge.swift
grep -Fq 'configuration.loginURL(raw)' OriginalAccountBridge.swift
grep -Fq 'client.explanationProof(accountId: accountId, body: body)' OriginalAccountBridge.swift
grep -Fq 'com.phrabit.accounts://auth/callback' CaptureAuthConfiguration.swift
grep -Fq 'action == "login"' OriginalAccountBridge.swift
grep -Fq 'GuestTabsConfiguration(settings: bundle.infoDictionary' StudyScreen.swift
grep -Fq 'PhrabitTextPilotHost: "invalid.example"' study.yml
if grep -Eq 'connecting = true|beta-web|beta-voice' GuestTabsConfiguration.swift StudyScreen.swift; then exit 1; fi
if grep -Fq 'URLRequest(' GuestTabsConfiguration.swift; then exit 1; fi
if grep -E 'studyTarget|[.]lesson\(|case "study"|submitStoppedRecording|/guest/capture|com[.]phrabit[.]app://' \
    GuestBetaTranslation.swift GuestTabsConfiguration.swift OriginalAccountBridge.swift CaptureAuthConfiguration.swift \
    IntegratedBridge.swift DailyBeta.swift PilotBrowser.swift ../OfflineTrial/TrialSession.swift; then exit 1; fi
echo "PASS isolated login, pinned preview, no AI connection or audio upload"
if [[ "${GITHUB_WORKFLOW:-}" != "iPhone text pilot - unsigned" ]]; then exit 0; fi
xcodegen generate --spec study.yml
derived="$RUNNER_TEMP/unsigned-unified"
host=phrabit-integration-preview-synthetic-renponpons-projects.vercel.app
digest="$(printf '%s' "$host" | shasum -a 256 | cut -d ' ' -f1)"
xcodebuild -project PhrabitTextPilot.xcodeproj -scheme PhrabitTextPilot -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO PROVISIONING_PROFILE_SPECIFIER= \
    INTEGRATION_PREVIEW_HOST="$host" STUDY_HOST_DIGEST="$digest" UNIFIED_API_HOST=invalid.example \
    UNIFIED_TEST_AUTH_ORIGIN=https://invalid.example PILOT_PREVIEW_HOST=invalid.example build
app="$derived/Build/Products/Release-iphoneos/PhrabitTextPilot.app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.phrabit.accounts
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "26.1"
test "$(plutil -extract CFBundleURLTypes.0.CFBundleURLSchemes.0 raw "$app/Info.plist")" = "com.phrabit.accounts"
test "$(plutil -extract StudyHostDigest raw "$app/Info.plist")" = "$digest"
test "$(plutil -extract PhrabitTabsOrigin raw "$app/Info.plist")" = "https://$host"
test "$(plutil -extract PhrabitGuestAPIOrigin raw "$app/Info.plist")" = "https://$host"
test "$(plutil -extract PhrabitTextPilotHost raw "$app/Info.plist")" = "invalid.example"
test "$(plutil -extract PhrabitTabsAuthOrigin raw "$app/Info.plist")" = "https://invalid.example"
test ! -e "$app/_CodeSignature"
test ! -e "$app/embedded.mobileprovision"
test ! -e "$app/PlugIns"
echo "PASS 26.1 unsigned build and isolated configuration"
