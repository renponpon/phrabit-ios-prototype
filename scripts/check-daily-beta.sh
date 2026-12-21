set -euo pipefail
cd "$(dirname "$0")/../native/ios/OfflineTrial"
xcrun swiftc -swift-version 5 -parse-as-library -D PHRABIT_FIXED_LAB -D PHRABIT_TEXT_PILOT \
    -D PHRABIT_VOICE_PILOT -D PHRABIT_DAILY_BETA -target "$(uname -m)-apple-macosx26.4" \
    ../OfflineLab/LabCore.swift ../OfflineLab/LabQuality.swift ../OfflineLab/LabModel.swift ../OfflineLab/LabSpeech.swift \
    TrialCore.swift TrialMeasurement.swift TrialSpeechPolicy.swift TrialDeck.swift TrialSession.swift \
    ../TextPilot/DailyBeta.swift TrialChecks.swift -o "$RUNNER_TEMP/daily-beta-checks"
"$RUNNER_TEMP/daily-beta-checks"
if [[ "${GITHUB_WORKFLOW:-}" != "iPhone text pilot - unsigned" ]]; then exit 0; fi
cd ../TextPilot
node --test ../../../scripts/integrated-preview.test.mjs
xcrun swiftc -swift-version 5 -parse-as-library -D PHRABIT_INTEGRATION_PREVIEW \
    IntegratedPreview.swift ../../../scripts/IntegratedPreviewChecks.swift -o "$RUNNER_TEMP/integrated-preview-checks"
"$RUNNER_TEMP/integrated-preview-checks"
xcodegen generate --spec daily.yml
derived="$RUNNER_TEMP/unsigned-integration-preview"
host=phrabit-integration-preview-synthetic-renponpons-projects.vercel.app
xcodebuild -project PhrabitTextPilot.xcodeproj -scheme PhrabitTextPilot -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO PROVISIONING_PROFILE_SPECIFIER= \
    CURRENT_PROJECT_VERSION=23.1 INTEGRATION_PREVIEW_HOST="$host" PILOT_PREVIEW_HOST=invalid.example \
    OTHER_SWIFT_FLAGS='$(inherited) -DPHRABIT_INTEGRATION_PREVIEW' build
app="$derived/Build/Products/Release-iphoneos/PhrabitTextPilot.app"
test ! -e "$app/_CodeSignature"
test ! -e "$app/embedded.mobileprovision"
test "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = com.phrabit.accounts
test "$(plutil -extract CFBundleVersion raw "$app/Info.plist")" = 23.1
test "$(plutil -extract PhrabitIntegrationHost raw "$app/Info.plist")" = "$host"
test "$(plutil -extract PhrabitTextPilotHost raw "$app/Info.plist")" = invalid.example
LC_ALL=C grep -aq 'phrabit:iphone-open' "$app/PhrabitTextPilot"
