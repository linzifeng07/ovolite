#!/usr/bin/env bash
set -euo pipefail

export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building unsigned iOS Release Runner.app..."
flutter build ios --release --no-codesign

PAYLOAD_DIR="$ROOT_DIR/build/ios/ipa_stage/Payload"
OUT_IPA="$ROOT_DIR/build/ios/MemeSync-stage0-unsigned.ipa"

rm -rf "$ROOT_DIR/build/ios/ipa_stage" "$OUT_IPA"
mkdir -p "$PAYLOAD_DIR"
cp -R "$ROOT_DIR/build/ios/iphoneos/Runner.app" "$PAYLOAD_DIR/"

(
  cd "$ROOT_DIR/build/ios/ipa_stage"
  zip -qry "$OUT_IPA" Payload
)

rm -rf "$ROOT_DIR/build/ios/ipa_stage"
echo "==> Done: $OUT_IPA"
ls -lh "$OUT_IPA"
