#!/bin/sh
# Downloads the official ONNX Runtime iOS xcframework from Microsoft's NuGet package
# (same runtime version as the Android build) and verifies the package SHA-256.
set -eu
VERSION=1.32.0
SHA256=a9150bc2992cbbb6722070da9910e1ffa989a8bfc67bdd5bb8e745ca755641db
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST="$ROOT/Vendor/onnxruntime.xcframework"
STAMP="$ROOT/Vendor/.onnxruntime-$VERSION"
[ -f "$STAMP" ] && [ -d "$DEST" ] && { echo "ONNX Runtime $VERSION already installed"; exit 0; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
curl -fsSL --retry 3 -o "$WORK/ort.nupkg" \
  "https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$VERSION/microsoft.ml.onnxruntime.$VERSION.nupkg"
echo "$SHA256  $WORK/ort.nupkg" | shasum -a 256 -c -
unzip -q "$WORK/ort.nupkg" runtimes/ios/native/onnxruntime.xcframework.zip -d "$WORK"
rm -rf "$DEST" "$ROOT"/Vendor/.onnxruntime-*
mkdir -p "$ROOT/Vendor"
unzip -q "$WORK/runtimes/ios/native/onnxruntime.xcframework.zip" -d "$ROOT/Vendor"
touch "$STAMP"
echo "Installed ONNX Runtime $VERSION to Vendor/"
