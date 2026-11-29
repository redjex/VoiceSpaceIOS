# VoiceSpace iOS

- Port of the Android app at github.com/redjex/VoiceSpace (private). Keep behaviour, copy and JSON formats in sync with it.
- Setup: `./scripts/fetch-onnxruntime.sh` (Vendor/ is gitignored). Project uses Xcode synchronized folders: new files in `VoiceSpace/` or `VoiceSpaceTests/` are picked up automatically.
- Build: `xcodebuild -project VoiceSpace.xcodeproj -scheme VoiceSpace -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build/dd build`
- Test: same with `test`. Real-model pipeline test needs env `TEST_RUNNER_VOICESPACE_MODELS` and `TEST_RUNNER_VOICESPACE_AUDIO` (exported in the shell, not passed as build settings).
- ONNX Runtime is the static C API xcframework from the Microsoft.ML.OnnxRuntime NuGet package; linking needs `-lc++ -lz -lsqlite3 -framework Network -framework Security -weak_framework CoreML`.
- `AVAudioFile.read` throws eofErr at end of file: always bound reads by `file.length`.
- Debug-only launch args for UI checks: `-VSScreen onboarding|login`, `-VSOpen <recording id>`.
