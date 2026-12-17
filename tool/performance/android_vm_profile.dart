import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    stderr
        .writeln('Usage: android_vm_profile.dart VM_URI OUTPUT_PREFIX SECONDS');
    exitCode = 64;
    return;
  }
  final uri = Uri.parse(args[0]);
  final socket = await WebSocket.connect(uri
      .replace(
        scheme: uri.scheme == 'https' ? 'wss' : 'ws',
        path: '${uri.path.endsWith('/') ? uri.path : '${uri.path}/'}ws',
      )
      .toString());
  final replies = StreamIterator<dynamic>(socket);
  var id = 0;

  Future<Map<String, dynamic>> call(String method,
      [Map<String, Object> params = const {}]) async {
    final request = ++id;
    socket.add(jsonEncode({
      'jsonrpc': '2.0',
      'id': request,
      'method': method,
      'params': params,
    }));
    while (await replies.moveNext()) {
      final reply = jsonDecode(replies.current as String) as Map;
      if (reply['id'] != request) continue;
      if (reply.containsKey('error')) {
        throw StateError('$method: ${reply['error']}');
      }
      return (reply['result'] as Map).cast<String, dynamic>();
    }
    throw StateError('VM service disconnected while running $method.');
  }

  try {
    final vm = await call('getVM');
    final isolate = (vm['isolates'] as List)
        .cast<Map>()
        .firstWhere((i) => i['name'] == 'main');
    final previousStreams =
        (await call('getVMTimelineFlags'))['recordedStreams'] as List;
    await call('setVMTimelineFlags', {
      'recordedStreams': ['Dart', 'Embedder', 'GC']
    });
    try {
      final start = (await call('getVMTimelineMicros'))['timestamp'] as int;
      await Future<void>.delayed(Duration(seconds: int.parse(args[2])));
      final end = (await call('getVMTimelineMicros'))['timestamp'] as int;
      final window = {
        'timeOriginMicros': start,
        'timeExtentMicros': end - start
      };
      final timeline = await call('getVMTimeline', window);
      await File('${args[1]}-timeline.json')
          .writeAsString(jsonEncode(timeline));
      final cpu = await call(
          'getCpuSamples', {...window, 'isolateId': isolate['id'] as String});
      await File('${args[1]}-cpu.json').writeAsString(jsonEncode(cpu));
      stdout.writeln(
          '${(timeline['traceEvents'] as List).length} timeline events and ${cpu['sampleCount']} CPU samples');
    } finally {
      await call('setVMTimelineFlags', {'recordedStreams': previousStreams});
    }
  } finally {
    await replies.cancel();
    await socket.close();
  }
}
