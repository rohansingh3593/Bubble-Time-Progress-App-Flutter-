// Match the browser storage API used by Hive 2.2.3.
// ignore: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' show window;

Future<bool> indexedDbExists(String name) =>
    _probeIndexedDb(name).timeout(const Duration(seconds: 5));

Future<bool> _probeIndexedDb(String name) async {
  var newDatabase = false;
  try {
    final database = await window.indexedDB!.open(
      name,
      version: 1,
      onUpgradeNeeded: (event) {
        event.target.transaction!.abort();
        newDatabase = true;
      },
    );
    database.close();
    return true;
  } catch (_) {
    if (newDatabase) return false;
    rethrow;
  }
}
