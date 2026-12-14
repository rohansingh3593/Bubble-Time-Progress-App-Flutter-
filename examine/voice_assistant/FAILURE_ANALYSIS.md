# Failure analysis

## Bare command verbs can create a literal task draft

**Case** VA_COMMAND_006. The parser recognizes create/edit verbs only when followed by text. Its final branch also accepts plain text as a new task title. Bare commands such as “Add”, “Rename” and “Complete” bypass the verb-specific branches and reach that plain-text fallback. “Create task” can leave “task” as the apparent title. The global voice entry can therefore offer a misleading creation review. The task form still requires confirmation, which limits accidental writes.

**Recommended fix** Validate incomplete command forms before the plain-text branch. Keep valid free-text task names and English/Hindi forms covered. Treat the regression test as the acceptance condition. Production parser behavior was left in place for the audit.

## Android build toolchain incompatibility

**Cases** VA_RELEASE_001 and VA_RELEASE_002. The debug and release attempts using Flutter's default JDK selection failed before Dart or native packaging. The environment selected the Android Studio JBR 25.0.4.1 and the repository pins Gradle 8.14, which does not support Java 25 at runtime. The Android doctor also reports missing command-line tools and unconfirmed licenses. Those findings are separate from the observed Java failure.

Both variants were retried with a checksum-verified portable JDK 21. The Gradle wrapper ran on Java 21 and reached Flutter's Gradle plugin. The plugin then rejected Gradle 8.14.0 because the installed Flutter 3.50.2 requires Gradle 9.3.1 or later. This prevented both APKs from being generated. The retry used the existing project validation and kept the original build configuration.

**Recommended fix** Pin a Flutter SDK compatible with the project's Gradle and Android Gradle Plugin versions, or upgrade the Android build stack together for Flutter 3.50.2. Set a compatible JDK and verify with `flutter doctor -v` and `gradlew --version`. Install the Android SDK command-line tools and review licenses if the next build requires packages. Re-run both build modes with verified model assets. [Gradle 8.14 Java compatibility](https://docs.gradle.org/8.14/userguide/compatibility.html)

## Other risk and triage notes

| Symptom | First evidence | Recommended fix if reproduced |
|---|---|---|
| Missing or truncated model | APK ZIP entries, pinned manifest, assistant message, FFI logs | Enforce asset preparation in packaging. Return a specific missing-model UI message for a failed individual asset load. |
| No sound with granted permission | Android mic indicator, privacy toggle, audio service logs, live level | Distinguish device-level microphone mute from Android runtime denial. Keep typed input available. |
| Incoming call leaves the UI listening | Watch background vs inactive transitions and the native recorder onDone event | Handle interrupted and ended streams explicitly. Only change lifecycle behavior with reproduced Android evidence. |
| Incorrect or empty final transcript | Meter response, known synthetic input, language, elapsed time and parser result | Isolate acoustic capture, native decoding and grammar. Keep review and required confirmation. |
| Loss of task after review | Saved task ID, scoped form output, Hive error and reopening result | Verify the actual storage write or recurrence update. Keep cloud tests separate from local baseline. |
| Flutter analysis returns nonzero | Analyzer log and existing source diagnostics | Address existing warnings and SDK deprecations in a separate change. Analyzer output alone cannot establish device behavior. |

The first automation run also found an interface-type error in a new widget test probe. The probe field now declares its actual `ValueNotifier<double>` type so it can be disposed. No assertion or production implementation was altered to correct that compilation error.
