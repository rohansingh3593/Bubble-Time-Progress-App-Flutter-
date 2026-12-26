# Dependency security

The installed application uses local storage, bundled assets, and the
device's local network. Keep the Flutter dependency lock checked in and run
`flutter pub get --enforce-lockfile` in CI. Review new runtime dependencies
for network access and include licenses for packaged assets.

The development-only Python lock lives at
[`tool/ci/requirements-test.txt`](../../tool/ci/requirements-test.txt). Install it
with `python -m pip install --require-hashes --only-binary=:all: -r tool/ci/requirements-test.txt`
and run `python -m pip check` before the local tooling tests. Keep a separate
environment for the tests so their dependencies stay out of the app.

CI checks dependencies, APK signing, app permissions and the release package
identity. See [repository checks](ci.md) and the
[Android release runbook](../operations/android-release.md).
