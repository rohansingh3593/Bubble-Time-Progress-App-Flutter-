import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Use the parser version already pinned by the Hive adapter generator.
// ignore: depend_on_referenced_packages
import 'package:analyzer/dart/analysis/utilities.dart';
// ignore: depend_on_referenced_packages
import 'package:analyzer/dart/ast/ast.dart';
// ignore: depend_on_referenced_packages
import 'package:analyzer/dart/ast/visitor.dart';

const _sourceDirectories = [
  'lib',
  'backend',
  'test',
  'integration_test',
  'android',
  'ios',
  'linux',
  'macos',
  'native',
  'windows',
  'web',
  'local_testing',
  'tool',
  'tools',
  'mobile_recovery',
];
const _sourceExtensions = {
  'c',
  'cc',
  'cpp',
  'dart',
  'h',
  'hpp',
  'java',
  'js',
  'kt',
  'm',
  'mm',
  'mjs',
  'ps1',
  'py',
  'sh',
  'swift',
  'ts',
};

typedef _Span = ({String name, int line, int lines, int decisions});

/// Run with no arguments for the working tree, or pass a Git revision.
Future<void> main(List<String> args) async {
  final revision = args.singleOrNull;
  if (args.length > 1 || (revision?.startsWith('-') ?? false)) {
    stderr.writeln('Usage: dart run tool/ci/code_quality_inventory.dart [rev]');
    exitCode = 64;
    return;
  }
  final files = _git(revision == null
          ? [
              'ls-files',
              '-z',
              '--cached',
              '--others',
              '--exclude-standard',
              '--',
              ..._sourceDirectories
            ]
          : [
              'ls-tree',
              '-rz',
              '--name-only',
              revision,
              '--',
              ..._sourceDirectories
            ])
      .split('\x00')
      .where((path) => _sourceExtensions.contains(path.split('.').last))
      .toSet()
      .toList()
    ..sort();
  final byLanguage = <String, ({int files, int lines})>{};
  final revisionSources = revision == null
      ? const <String, String>{}
      : await _readRevision(revision, files);
  final spans = <_Span>[];
  final classes = <_Span>[];
  final services = <MapEntry<String, int>>[];
  final dependencies = <String, Set<String>>{};
  var parserDiagnostics = 0;
  for (final path in files) {
    final file = File(path);
    if (revision == null && !file.existsSync()) continue;
    final source =
        revision == null ? file.readAsStringSync() : revisionSources[path]!;
    final lines = '\n'.allMatches(source).length +
        (source.isNotEmpty && !source.endsWith('\n') ? 1 : 0);
    final extension = path.split('.').last;
    final previous = byLanguage[extension] ?? (files: 0, lines: 0);
    byLanguage[extension] =
        (files: previous.files + 1, lines: previous.lines + lines);
    if (path.startsWith('lib/services/') || path == 'backend/main.py') {
      services.add(MapEntry(path, lines));
    }
    if (!path.startsWith('lib/') || extension != 'dart') continue;
    final parsed = parseString(content: source, throwIfDiagnostics: false);
    parserDiagnostics += parsed.errors.length;
    int lineOf(int offset) => parsed.lineInfo.getLocation(offset).lineNumber;
    parsed.unit.accept(_Declarations(path, lineOf, spans, classes));
    dependencies[path] = {
      for (final directive
          in parsed.unit.directives.whereType<ImportDirective>())
        for (final literal in [
          directive.uri,
          for (final configuration in directive.configurations)
            configuration.uri,
        ])
          if (_localImport(path, literal.stringValue) case final String target)
            target,
    };
  }
  stdout.writeln(
      'Source inventory (physical lines, including comments and generated source)');
  for (final entry in byLanguage.entries) {
    stdout.writeln(
        '${entry.key}: ${entry.value.files} files, ${entry.value.lines} lines');
  }
  stdout.writeln(
      'Total: ${byLanguage.values.fold(0, (total, item) => total + item.files)}'
      ' files, ${byLanguage.values.fold(0, (total, item) => total + item.lines)} lines');
  services.sort((a, b) => b.value.compareTo(a.value));
  stdout.writeln('Largest service files: ${services.take(5).toList()}');
  _list('Largest Dart classes', classes, (span) => span.lines);
  _list('Longest Dart methods/functions', spans, (span) => span.lines);
  _list('Highest Dart decision counts', spans, (span) => span.decisions);
  stdout.writeln('Dart parser diagnostics: $parserDiagnostics');
  stdout.writeln('Internal Dart lib imports: '
      '${dependencies.values.expand((paths) => paths).where(dependencies.containsKey).length}');
  stdout.writeln('Dart lib import cycles: ${_importCycles(dependencies)}');
}

String _git(List<String> args) {
  final result = Process.runSync('git', args, stdoutEncoding: utf8);
  if (result.exitCode != 0) throw StateError(result.stderr.toString());
  return result.stdout as String;
}

Future<Map<String, String>> _readRevision(
    String revision, List<String> files) async {
  final process = await Process.start('git', ['cat-file', '--batch']);
  final output = process.stdout.fold(BytesBuilder(), (bytes, chunk) {
    bytes.add(chunk);
    return bytes;
  });
  final errors = process.stderr.transform(utf8.decoder).join();
  for (final file in files) {
    process.stdin.writeln('$revision:$file');
  }
  await process.stdin.close();
  if (await process.exitCode != 0) throw StateError(await errors);
  final bytes = (await output).takeBytes();
  final sources = <String, String>{};
  var offset = 0;
  for (final file in files) {
    final endOfHeader = bytes.indexOf(10, offset);
    if (endOfHeader < 0) throw StateError('Missing Git blob for $file');
    final header = ascii.decode(bytes.sublist(offset, endOfHeader)).split(' ');
    if (header.length != 3 || header[1] != 'blob') {
      throw StateError('Expected a Git blob for $file');
    }
    final start = endOfHeader + 1;
    final end = start + int.parse(header[2]);
    sources[file] = utf8.decode(Uint8List.sublistView(bytes, start, end));
    offset = end + 1; // Git follows every blob with a newline.
  }
  return sources;
}

void _list(String label, List<_Span> spans, int Function(_Span) score) {
  spans.sort((a, b) => score(b).compareTo(score(a)));
  stdout.writeln(label);
  for (final span in spans.take(5)) {
    stdout.writeln(
        '  ${span.name}:${span.line}: ${span.lines} lines, ${span.decisions} decisions');
  }
}

String? _localImport(String file, String? target) {
  if (target == null) return null;
  const prefix = 'package:momentum/';
  if (target.startsWith(prefix)) {
    return 'lib/${target.substring(prefix.length)}';
  }
  final uri = Uri.tryParse(target);
  return uri == null || uri.hasScheme
      ? null
      : Uri.parse(file).resolveUri(uri).path;
}

List<List<String>> _importCycles(Map<String, Set<String>> imports) {
  Set<String> reachable(String file) {
    final visited = <String>{};
    final pending = [file];
    while (pending.isNotEmpty) {
      final next = pending.removeLast();
      if (visited.add(next)) pending.addAll(imports[next] ?? const {});
    }
    return visited;
  }

  final examined = <String>{};
  final cycles = <List<String>>[];
  for (final file in imports.keys) {
    if (examined.contains(file)) continue;
    final component = reachable(file)
        .where((other) => reachable(other).contains(file))
        .toList()
      ..sort();
    examined.addAll(component);
    if (component.length > 1 || imports[file]!.contains(file)) {
      cycles.add(component);
    }
  }
  return cycles;
}

class _Declarations extends GeneralizingAstVisitor<void> {
  _Declarations(this.path, this.lineOf, this.spans, this.classes);

  final String path;
  final int Function(int) lineOf;
  final List<_Span> spans;
  final List<_Span> classes;

  @override
  void visitNode(AstNode node) {
    switch (node) {
      case ClassDeclaration():
        _record(node, node.name.lexeme, classes);
      case MethodDeclaration():
        _record(node, node.name.lexeme, spans, body: node.body);
      case FunctionDeclaration():
        _record(node, node.name.lexeme, spans,
            body: node.functionExpression.body);
    }
    super.visitNode(node);
  }

  void _record(AnnotatedNode node, String name, List<_Span> destination,
      {FunctionBody? body}) {
    final line = lineOf(node.firstTokenAfterCommentAndMetadata.offset);
    final counter = _Decisions();
    body?.accept(counter);
    destination.add((
      name: '$path $name',
      line: line,
      lines: lineOf(node.end - 1) - line + 1,
      decisions: counter.count,
    ));
  }
}

class _Decisions extends GeneralizingAstVisitor<void> {
  var count = 0;

  @override
  void visitNode(AstNode node) {
    if (node is IfStatement ||
        node is IfElement ||
        node is ConditionalExpression ||
        node is ForStatement ||
        node is ForElement ||
        node is WhileStatement ||
        node is DoStatement ||
        node is CatchClause ||
        node is SwitchCase ||
        node is SwitchExpressionCase ||
        (node is BinaryExpression &&
            const {'&&', '||', '??'}.contains(node.operator.lexeme))) {
      count++;
    }
    super.visitNode(node);
  }
}
