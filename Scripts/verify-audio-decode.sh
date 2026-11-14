#!/usr/bin/env bash
#
# Pins one piece of AVFoundation behaviour that cost a whole acceptance test.
#
# `AVAudioFile.read(into:)` THROWS at end of file. It does not return a buffer with
# `frameLength == 0`. A decode loop written as `while true { try read(); if frameLength == 0
# { break } }` therefore reads the entire file and then throws on the next read — every time,
# for every recording. On device that surfaced as "OSStatus error -39" (eofErr), which reads
# like a corrupt file rather than an off-by-one-read.
#
# `CaptureCoordinator.decode` drives its loop off `framePosition < length` instead. This script
# re-checks that the assumption behind that choice still holds, because if a future SDK changes
# it the symptom will again be a plausible-looking file error rather than an obvious one.
#
# Run: ./Scripts/verify-audio-decode.sh

set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SDK="$(xcrun --show-sdk-path)"

say -o "$WORK/sample.m4a" --data-format=aac \
  "This is a sample recording used to verify the audio decode loop."

cat > "$WORK/check.swift" <<'SWIFT'
import AVFoundation

let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else {
    print("FAIL: could not allocate a buffer"); exit(1)
}

// 1. Does a zero-length read ever happen, or does it throw first?
var threwAtEOF = false
while true {
    do { try file.read(into: buffer) } catch { threwAtEOF = true; break }
    if buffer.frameLength == 0 { break }
}

// 2. Does the framePosition-driven loop read the whole file without throwing?
file.framePosition = 0
var total: AVAudioFramePosition = 0
do {
    while file.framePosition < file.length {
        try file.read(into: buffer)
        if buffer.frameLength == 0 { break }
        total += AVAudioFramePosition(buffer.frameLength)
    }
} catch {
    print("FAIL: the framePosition-driven loop threw — \(error)"); exit(1)
}

guard total == file.length else {
    print("FAIL: read \(total) frames but the file holds \(file.length)"); exit(1)
}

print(threwAtEOF
      ? "OK: read(into:) still throws at EOF, and the framePosition loop reads all \(total) frames cleanly."
      : "NOTE: read(into:) no longer throws at EOF on this SDK. The framePosition loop still works, so nothing is broken — but the comment in CaptureCoordinator.decode is now out of date.")
SWIFT

swiftc -swift-version 6 -sdk "$SDK" -target arm64-apple-macos14.0 \
  -o "$WORK/check" "$WORK/check.swift"
"$WORK/check" "$WORK/sample.m4a"
