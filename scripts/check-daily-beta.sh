set -euo pipefail
cd "$(dirname "$0")/../native/ios/OfflineTrial"
xcrun swiftc -swift-version 5 -parse-as-library -D PHRABIT_FIXED_LAB -D PHRABIT_TEXT_PILOT \
    -D PHRABIT_VOICE_PILOT -D PHRABIT_DAILY_BETA -target "$(uname -m)-apple-macosx26.4" \
    ../OfflineLab/LabCore.swift ../OfflineLab/LabQuality.swift ../OfflineLab/LabModel.swift ../OfflineLab/LabSpeech.swift \
    TrialCore.swift TrialMeasurement.swift TrialSpeechPolicy.swift TrialDeck.swift TrialSession.swift \
    ../TextPilot/DailyBeta.swift TrialChecks.swift -o "$RUNNER_TEMP/daily-beta-checks"
"$RUNNER_TEMP/daily-beta-checks"
cd ../TextPilot
node --test ../../../scripts/integrated-preview.test.mjs
xcrun swiftc -swift-version 5 -parse-as-library -D PHRABIT_INTEGRATION_PREVIEW \
    -target "$(uname -m)-apple-macosx26.4" \
    IntegratedPreview.swift ../OfflineTrial/TrialSession.swift ../../../scripts/IntegratedPreviewChecks.swift -o "$RUNNER_TEMP/integrated-preview-checks"
"$RUNNER_TEMP/integrated-preview-checks"
if [[ "${GITHUB_WORKFLOW:-}" != "iPhone text pilot - unsigned" ]]; then exit 0; fi
xcodegen generate --spec integration.yml
derived="$RUNNER_TEMP/unsigned-integration-preview"
host=phrabit-integration-preview-synthetic-renponpons-projects.vercel.app
xcodebuild -project PhrabitTextPilot.xcodeproj -scheme PhrabitTextPilot -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO PROVISIONING_PROFILE_SPECIFIER= \
    CURRENT_PROJECT_VERSION=23.1 INTEGRATION_PREVIEW_HOST="$host" PILOT_PREVIEW_HOST=invalid.example build
app="$derived/Build/Products/Release-iphoneos/PhrabitTextPilot.app"
PYTHONPATH=../../../scripts python3 -B -c 'import sys, text_pilot_distribution as pilot; pilot.inspect(pilot.Path(sys.argv[1]), "23.1", sys.argv[2])' "$app" "$host"
node --test ../../../scripts/integrated-study.test.mjs
xcodegen generate --spec study.yml
derived="$RUNNER_TEMP/unsigned-integrated-study"
digest="$(printf '%s' "$host" | shasum -a 256 | cut -d ' ' -f1)"
xcodebuild -project PhrabitTextPilot.xcodeproj -scheme PhrabitTextPilot -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO PROVISIONING_PROFILE_SPECIFIER= \
    CURRENT_PROJECT_VERSION=25.1 INTEGRATION_PREVIEW_HOST="$host" STUDY_HOST_DIGEST="$digest" \
    PILOT_PREVIEW_HOST=phrabit-text-pilot-synthetic-renponpons-projects.vercel.app build
app="$derived/Build/Products/Release-iphoneos/PhrabitTextPilot.app"
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = "25.1"
test "$(plutil -extract StudyHostDigest raw "$app/Info.plist")" = "$digest"
test "$(plutil -extract PhrabitIntegrationHost raw "$app/Info.plist")" = "$host"
test ! -e "$app/embedded.mobileprovision"
bash ../../../scripts/check-unified.sh
