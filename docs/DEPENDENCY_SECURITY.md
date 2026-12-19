# Dependency inventory and security checks

Deploy the Python 3.12 backend using [requirements.txt](../backend/requirements.txt). This lock lists all six direct runtime requirements and their 13 transitive dependencies. It includes Uvicorn's WebSocket transport. The application and test packages in [requirements-ci.txt](../backend/requirements-ci.txt) use the same runtime pins and add `pytest`, Starlette's `httpx2` test client, `defusedxml` for the Android backup policy tests, and their dependencies. CI installs the two locks together, checks installed package consistency, and fails if a runtime pin differs.

From the repository root, use a fresh virtual environment for deployments and test installations.

```bash
python -m pip install --require-hashes --only-binary=:all: -r backend/requirements.txt
python -m pip check
```

After reviewing a dependency change, regenerate both locks with uv. Review the resulting versions and hashes, and run the backend tests and audits before deploying.

```bash
uv pip compile --universal --python-version 3.12 --generate-hashes --no-header --no-annotate \
  --output-file backend/requirements.txt backend/requirements.in
uv pip compile --universal --python-version 3.12 --generate-hashes --no-header --no-annotate \
  --output-file backend/requirements-ci.txt backend/requirements-ci.in
```

Repository checks run `pip-audit` against both Python locks and OSV-Scanner against [pubspec.lock](../pubspec.lock) and the [web test tooling lock](../tool/ci/web/package-lock.json). Flutter CI installs with `flutter pub get --enforce-lockfile`. Separate OSV queries check the exact pinned Gradle distribution and llama.cpp revision. A reported advisory or scanner failure fails the security job. This applies to every reported severity, including high and critical findings.

## Compatibility and lifecycle

- Flutter 3.50.3, Android Gradle Plugin 9.3.1, Kotlin Gradle Plugin 2.4.20, JDK 21, and NDK 28.2.13676358 remain pinned. Gradle 9.9.4 is the first public 9.x release covering all 12 published high or critical findings matching the previous 9.5.0 pin. The wrapper validates Gradle's published SHA-256. Kotlin permits newer Gradle versions and distinguishes them from its fully tested range through 9.7.0, so review Android build and test results when promoting this pin. [Gradle advisories](https://github.com/gradle/gradle/security/advisories) · [Gradle releases](https://docs.gradle.org/9.9.4/release-notes.html) · [Kotlin compatibility](https://kotlinlang.org/docs/whatsnew2420.html#gradle)
- Motor 3.7.1 is deprecated and receives critical fixes through May 14, 2027. Keep the application on the compatible driver for this release and schedule a separate PyMongo Async migration with transaction and synchronization regression coverage before that deadline. [Motor requirements](https://motor.readthedocs.io/en/stable/requirements.html)
- Uvicorn's pinned `websockets` transport supports the message and queue limits documented in the [backend deployment guide](BACKEND_DEPLOYMENT.md). Uvicorn deprecates this implementation. Verify equivalent message and queue limits before switching to its successor. The dependency test connects over loopback and checks the message limit on the actual server protocol. [Uvicorn settings](https://uvicorn.dev/settings/)
