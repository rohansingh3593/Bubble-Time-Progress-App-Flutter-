class MagicModelException implements Exception {
  const MagicModelException(this.message);
  final String message;

  @override
  String toString() => message;
}

class LocalMagicGeneration {
  const LocalMagicGeneration(this.result, this.cancel);

  final Future<String> result;
  final void Function() cancel;
}
