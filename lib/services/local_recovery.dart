import 'dart:io' show FileSystemException, Platform;

/// Matches platform error codes without inspecting a private filesystem path.
bool isStorageFull(Object error) {
  if (error is! FileSystemException) return false;
  final code = error.osError?.errorCode;
  return Platform.isWindows
      ? code == 39 || code == 112
      : code == 28 || code == 122;
}

const storageFullMessage =
    'Device storage is full. Free some space, then try again.';

class StaleTaskReference extends StateError {
  StaleTaskReference() : super('The task or subtask is no longer available.');
}

class FocusSessionChanged extends StateError {
  FocusSessionChanged() : super('The focus session changed.');
}

String localWriteMessage(Object error, String fallback) => switch (error) {
      StaleTaskReference() =>
        'The task or subtask was removed or changed. Return to the latest task.',
      FocusSessionChanged() =>
        'Another focus session replaced this one. Close this session and reopen Focus.',
      _ when isStorageFull(error) => storageFullMessage,
      _ => fallback,
    };
