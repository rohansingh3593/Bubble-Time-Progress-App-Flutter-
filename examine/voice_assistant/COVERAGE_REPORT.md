# Verification coverage

| Capability | Automated coverage | Physical evidence still needed |
|---|---|---|
| Parser and task rules | Existing parser/service unit tests and task form widget tests | Language and accent recognition under real acoustic conditions |
| Preparation and permissions | Startup error and unsupported state widget probes; APK content and manifest check; native recorder acquisition in the lifecycle suite | First grant, denial, permanent denial, settings revocation, system microphone toggle, intentional missing-model APK |
| Recognition | Host native decoder uses public PCM; Android live test requires observed acoustic signal and validates a final spoken update, silence and timeout | Installed app, long/short phrasing, varied accents, background noise, recoverability |
| Command changes | Typed Android integration checks selected ID, fields, invalid commands and repeated confirmation; live suite checks spoken update and 20 unique persisted tasks | Stock app navigation, global completion, real release-mode persistence |
| Lifecycle and resource use | Widget pause/cancel and timer cases; Android real recorder cancel, route close and reacquisition | Home, lock and unlock, call interruption, process restart, microphone indicator, memory trends |
| Network | Native decoder and application design use local files and Hive | Measured offline and mid-recording network transitions; optional staging sync |
| APKs | Build and inspect both modes; verify installed permission if explicitly authorized | Standalone debug and release audio, fresh install, upgrade and release signing |
| TTS and partial STT | Outside scope because the app emits a final transcript and has no TTS implementation | None unless the feature is added |

The device suite uses production widgets, actual task persistence and native recording. Its small test app supplies an isolated entry route. Complete standalone testing to cover `MyApp`, real navigation, release optimization and the exact APK being shipped.

Readiness requires real device evidence in addition to the automated suites. Count a 20-command run only when the exact titles and unique IDs survive reopening the store. Treat logged durations as observed measurements for that handset and build. No product latency service level was provided.
