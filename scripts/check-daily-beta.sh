set -euo pipefail
cd "$(dirname "$0")/../native/ios/OfflineTrial"
xcrun swiftc -swift-version 5 -parse-as-library -D PHRABIT_FIXED_LAB -D PHRABIT_TEXT_PILOT \
    -D PHRABIT_VOICE_PILOT -D PHRABIT_DAILY_BETA -target "$(uname -m)-apple-macosx26.4" \
    ../OfflineLab/LabCore.swift ../OfflineLab/LabQuality.swift ../OfflineLab/LabModel.swift ../OfflineLab/LabSpeech.swift \
    TrialCore.swift TrialMeasurement.swift TrialSpeechPolicy.swift TrialDeck.swift TrialSession.swift \
    ../TextPilot/DailyBeta.swift TrialChecks.swift -o "$RUNNER_TEMP/daily-beta-checks"
"$RUNNER_TEMP/daily-beta-checks"
