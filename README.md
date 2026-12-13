# VoiceSpace для iOS

Нативный порт Android-приложения [VoiceSpaceAndroid](https://github.com/VoiceSpace/VoiceSpaceAndroid) на SwiftUI (iOS 17+, iPhone).
Сервер авторизации (`server/` в Android-репозитории) используется без изменений.

## Что перенесено

| Android | iOS |
|---|---|
| `MainActivity` — вход Google/Telegram | `UI/LoginView.swift` |
| `OnboardingActivity` — три экрана | `UI/OnboardingView.swift` |
| `GlowBackgroundView` — AGSL-сияние | `UI/Aurora.metal` + `AuroraBackground.swift` (тот же шейдер на Metal) |
| `AuthClient` / `AuthController` — PKCE, `/auth/start`, `/auth/exchange`, `/me`, выход | `Auth/` — Keychain (`ThisDeviceOnly`) вместо AndroidKeyStore, `ASWebAuthenticationSession` вместо системного браузера |
| `RecordingsActivity` / `RecordingsView` | `Workspace/` — библиотека, запись, импорт, воспроизведение, стенограмма «По времени / По спикерам» |
| `RecordingStore`, `PcmRecorder` | `Storage/` — тот же JSON-формат, WAV 16 кГц mono, восстановление прерванных записей |
| `AudioDecoder`, `GigaAm*`, `Nemotron*`, `TranscriptionPipeline` | `Speech/` — построчный порт, тот же sinc-ресемплер, фронтенды и RNNT/AOSC |
| `SpeechModels` | `Speech/SpeechModels.swift` — те же закреплённые ревизии, SHA-256, Range-докачка, 3 попытки |

Как и на Android, приложение открывает локальную библиотеку без входа. Вход в аккаунт — через меню «⋯ → Войти в аккаунт»
(онбординг показывается перед первым входом). Записи аккаунта и локальные записи хранятся раздельно.

## Сборка

```sh
./scripts/fetch-onnxruntime.sh   # ONNX Runtime 1.32.0 из официального NuGet Microsoft, проверка SHA-256
open VoiceSpace.xcodeproj
```

Для настоящего входа скопируйте `Config/Auth.xcconfig.example` в `Config/Auth.xcconfig` и укажите HTTPS-адрес сервера.
Без него вход честно недоступен. Для Debug в симуляторе допускается `http://localhost:8787`.

## Тесты

```sh
xcodebuild test -project VoiceSpace.xcodeproj -scheme VoiceSpace -destination 'platform=iOS Simulator,name=iPhone 17'
```

Сквозной тест с настоящими моделями (запускается, если заданы пути; иначе пропускается):

```sh
TEST_RUNNER_VOICESPACE_MODELS=/path/to/models TEST_RUNNER_VOICESPACE_AUDIO=/path/to/speech.aiff xcodebuild test ...
```

## Ограничения

- Интерфейс библиотеки использует Roboto (OFL, как Android `sans-serif`). Шрифты Matter скопированы из Android-проекта; лицензия на встраивание не проверена (см. `design/FONTS.md` там).
- Производительность и память на реальных iPhone не проверены, только симулятор.
- iOS приостанавливает приложение в фоне: запись останавливается (как в Android `onPause`), длинная расшифровка/загрузка
  получает лишь короткое фоновое время.
