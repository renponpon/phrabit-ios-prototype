set -euo pipefail
cd "$(dirname "$0")/../native/ios/OfflineTrial"
work=$(mktemp -d "${RUNNER_TEMP:-$PWD}/.speech-check.XXXXXXXX")
trap 'rm -f "$work/policy" "$work/replay" "$work/input.aiff" "$work/input.caf"; rmdir "$work"' EXIT

flags=(-swift-version 5 -parse-as-library)
xcrun swiftc "${flags[@]}" TrialSpeechPolicy.swift TrialSpeechChecks.swift -o "$work/policy"
"$work/policy"

ios=(-typecheck -target arm64-apple-ios27.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)"
     -D PHRABIT_FIXED_LAB -D PHRABIT_OFFLINE_TRIAL)
sources=(TrialSpeechPolicy.swift TrialSpeech.swift)
xcrun --sdk iphoneos swiftc "${flags[@]}" "${ios[@]}" "${sources[@]}"
xcrun --sdk iphoneos swiftc "${flags[@]}" "${ios[@]}" -D PHRABIT_SPEECH_STREAM "${sources[@]}"

echo "iOS control and streaming type checks passed"
xcrun --sdk macosx swiftc "${flags[@]}" -target "$(uname -m)-apple-macosx27.0" \
    -D PHRABIT_SPEECH_STREAM "${sources[@]}" ../../../scripts/TrialSpeechReplay.swift -o "$work/replay"
version=$(sw_vers -productVersion)
if (( ${version%%.*} < 27 )); then
    echo "::notice::SKIP speech measurement: requires macOS 27 or newer."
    exit 0
fi
replay() {
    "$work/replay" "$@" || {
        status=$?
        if (( status == 77 )); then exit 0; fi
        exit "$status"
    }
}
replay --preflight
voice=$(say -v '?' | awk '/^(Kyoko|Otoya)[[:space:]]+ja[_-]JP[[:space:]]/ && !found { print $1; found=1 }')
if [[ -z "$voice" ]]; then
    echo "::notice::SKIP speech measurement: no installed Japanese Kyoko or Otoya voice."
    exit 0
fi
say -v "$voice" -o "$work/input.aiff" '明日の朝、駅の前で待ち合わせましょう。'
afconvert -f caff -d LEI16@16000 -c 1 "$work/input.aiff" "$work/input.caf"
replay "$work/input.caf"
