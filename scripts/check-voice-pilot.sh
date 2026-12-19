set -euo pipefail
cd "$(dirname "$0")/../native/ios/OfflineTrial"
flags=(-swift-version 5 -parse-as-library -D PHRABIT_TEXT_PILOT -D PHRABIT_VOICE_PILOT)
checks=(TrialSession.swift ../../../scripts/VoicePilotChecks.swift)
xcrun swiftc "${flags[@]}" "${checks[@]}" -o "$RUNNER_TEMP/voice-contract"
"$RUNNER_TEMP/voice-contract"
xcrun --sdk macosx swiftc "${flags[@]}" -D PHRABIT_SPEECH_STREAM -target "$(uname -m)-apple-macosx27.0" \
    TrialSpeech.swift TrialSpeechPolicy.swift "${checks[@]}" -o "$RUNNER_TEMP/voice-pcm"
version=$(sw_vers -productVersion)
if (( ${version%%.*} >= 27 )); then
    "$RUNNER_TEMP/voice-pcm"
else
    echo "::notice::Voice PCM check compiled only; needs macOS 27."
fi
