class MagicModelException implements Exception {
  const MagicModelException(this.message, {this.canRetry = true});
  final String message;
  final bool canRetry;

  @override
  String toString() => message;
}

class LocalMagicGeneration {
  const LocalMagicGeneration(this.result, this.cancel);

  final Future<String> result;
  final void Function() cancel;
}
