import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/task_model.dart';
import '../models/task_step.dart';
import 'sync_endpoint.dart';
import 'sync_socket.dart' if (dart.library.io) 'sync_socket_io.dart';

class ApiClient {
  ApiClient({
    String baseUrl = 'https://api.momentum.com',
    required this.accessToken,
    http.Client? httpClient,
  })  : baseUrl = _validatedBaseUrl(baseUrl),
        _httpClient = httpClient ?? http.Client();

  final String baseUrl;
  final String accessToken;
  final http.Client _httpClient;
  bool supportsPagedSnapshot = false;

  static String _validatedBaseUrl(String url) {
    if (!validSyncEndpoint(url)) {
      throw const FormatException('The sync API URL is invalid.');
    }
    return url.replaceFirst(RegExp(r'/+$'), '');
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $accessToken',
      };

  Future<String> fetchOwner() async => (await fetchSyncSession()).owner;

  Future<({String owner, DateTime? expiresAt})> fetchSyncSession() async {
    final response = await _sendSyncRequest(
        'GET', Uri.parse('$baseUrl/sync/session?task_snapshot=true'));
    _ensureSuccess(response);
    final session = _jsonObject(response);
    final owner = session['user_id'];
    if (owner is! String || owner.trim().isEmpty) {
      throw const FormatException('The server did not return a sync owner.');
    }
    final expiry = session['expires_at'];
    final expiresAt = expiry is String ? DateTime.tryParse(expiry) : null;
    if (expiry != null && (expiresAt == null || !expiresAt.isUtc)) {
      throw const FormatException(
          'The server returned an invalid session expiry.');
    }
    supportsPagedSnapshot = session['task_snapshot_version'] == 2;
    return (owner: owner, expiresAt: expiresAt);
  }

  Future<Map<String, dynamic>> fetchTaskSnapshotPage(String? cursor) async {
    final response = await _sendSyncRequest(
      'GET',
      Uri.parse('$baseUrl/sync/v2/task-snapshot').replace(
        queryParameters: cursor == null ? null : {'cursor': cursor},
      ),
      maxResponseBytes: 512 * 1024,
    );
    _ensureSuccess(response);
    if (response.statusCode != 200) {
      throw const FormatException('The task snapshot page was incomplete.');
    }
    return _jsonObject(response);
  }

  /// Legacy servers return a plain list. Only an explicitly complete,
  /// owner-verified response can be used to reconcile missing cloud tasks.
  Future<({List<dynamic> records, bool authoritative})> fetchTaskSnapshot(
      String owner) async {
    final response = await _sendSyncRequest(
      'GET',
      Uri.parse('$baseUrl/tasks')
          .replace(queryParameters: {'snapshot': 'true'}),
      maxResponseBytes: 8 * 1024 * 1024,
    );
    _ensureSuccess(response);
    final decoded = _decodeJson(response);
    if (decoded is List) return (records: decoded, authoritative: false);
    if (decoded is! Map ||
        decoded['user_id'] != owner ||
        decoded['tasks'] is! List) {
      throw const FormatException(
          'The task snapshot owner could not be verified.');
    }
    return (
      records: decoded['tasks'] as List,
      authoritative: response.statusCode == 200 &&
          decoded['complete'] == true &&
          decoded['next_cursor'] == null &&
          decoded['has_more'] != true,
    );
  }

  Future<Map<String, dynamic>> createTask(Task task) async {
    final response = await _sendSyncRequest(
      'POST',
      Uri.parse('$baseUrl/tasks'),
      body: taskToPayload(task),
    );
    _ensureSuccess(response);
    return _taskAcknowledgement(response, task);
  }

  Future<Map<String, dynamic>> updateTask(
    Task task,
    Map<String, dynamic> changes, {
    required String? expectedUpdatedAt,
    String? expectedRecordId,
  }) async {
    final uri = _taskUri(taskCloudId(task));
    final response = await _sendSyncRequest(
      'PUT',
      uri.replace(
        pathSegments:
            expectedRecordId == null ? null : [...uri.pathSegments, 'revision'],
        queryParameters: {
          'expected_updated_at': expectedUpdatedAt ?? '',
          if (expectedRecordId != null) 'expected_record_id': expectedRecordId,
        },
      ),
      body: {...changes, 'entity_id': task.id},
    );
    _ensureSuccess(response);
    return _taskAcknowledgement(response, task);
  }

  Future<void> deleteTask(Task task) async {
    final response = await _sendSyncRequest(
      'DELETE',
      _taskUri(taskCloudId(task))
          .replace(queryParameters: {'entity_id': task.id}),
    );
    _ensureSuccess(response);
    if (response.statusCode != 204 &&
        _jsonObject(response)['task_id'] != taskCloudId(task)) {
      throw const FormatException('Invalid delete acknowledgement.');
    }
  }

  Future<void> deleteTaskAtRevision(Task task,
      {required String updatedAt, required String recordId}) async {
    final uri = _taskUri(taskCloudId(task));
    final response = await _sendSyncRequest(
      'DELETE',
      uri.replace(
        pathSegments: [...uri.pathSegments, 'revision'],
        queryParameters: {
          'entity_id': task.id,
          'expected_updated_at': updatedAt,
          'expected_record_id': recordId,
        },
      ),
    );
    _ensureSuccess(response);
    if (_jsonObject(response)['task_id'] != taskCloudId(task)) {
      throw const FormatException('Invalid delete acknowledgement.');
    }
  }

  Future<http.Response> _sendSyncRequest(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    int? maxResponseBytes,
  }) {
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(method, uri, abortTrigger: abort.future)
          ..headers.addAll(_headers)
          ..followRedirects = false;
    if (body != null) request.body = jsonEncode(body);

    Future<http.Response> send() async {
      final response = await _httpClient.send(request);
      if (maxResponseBytes == null) return http.Response.fromStream(response);

      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > maxResponseBytes) {
          if (!abort.isCompleted) abort.complete();
          throw const FormatException(
              'The task snapshot response was too large.');
        }
        bytes.add(chunk);
      }
      return http.Response.bytes(bytes.takeBytes(), response.statusCode,
          headers: response.headers, request: request);
    }

    return send().timeout(const Duration(seconds: 8), onTimeout: () {
      abort.complete();
      throw TimeoutException('The sync request timed out.');
    });
  }

  Map<String, dynamic> _taskAcknowledgement(http.Response response, Task task) {
    final result = _jsonObject(response);
    final saved = result['task'];
    if (saved is! Map ||
        saved['task_id'] != taskCloudId(task) ||
        (saved['entity_id'] != null && saved['entity_id'] != task.id)) {
      throw const FormatException('Invalid task write acknowledgement.');
    }
    return result;
  }

  static Map<String, dynamic> _jsonObject(http.Response response) {
    final decoded = _decodeJson(response);
    if (decoded is Map<String, dynamic>) return decoded;
    throw const FormatException('The server did not return a JSON object.');
  }

  static Object? _decodeJson(http.Response response) {
    // A parse error can embed the entire response in FormatException.source.
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw const FormatException('The server returned invalid JSON.');
    }
  }

  Future<Map<String, dynamic>> updateTaskTime({
    required String taskId,
    required String title,
    required String startTime,
    required String endTime,
  }) async {
    final response = await _sendSyncRequest(
      'PUT',
      _taskUri(taskId),
      body: {
        'title': title,
        'start_time': startTime,
        'end_time': endTime,
        'status': 'scheduled',
      },
    );
    _ensureSuccess(response);
    return _jsonObject(response);
  }

  Future<Map<String, dynamic>> completeTask(String taskId) async {
    final response = await _sendSyncRequest(
      'PUT',
      _taskUri(taskId),
      body: {
        'status': 'completed',
        'done': true,
      },
    );
    _ensureSuccess(response);
    return _jsonObject(response);
  }

  void close() {
    _httpClient.close();
  }

  Uri _taskUri(String id) =>
      Uri.parse('$baseUrl/tasks/${Uri.encodeComponent(id)}');

  static String taskCloudId(Task task) => task.legacyCloudId ?? task.id;

  static String legacyTaskCloudId(Task task) {
    final date = task.dueDate.toIso8601String().split('T').first;
    final title = _slug(task.task);
    final category = _slug(task.category);
    return '$date-$category-$title';
  }

  static Map<String, dynamic> taskToPayload(Task task) {
    final startTime = _timeFromDate(task.dueDate);
    final endTime = task.estimatedMinutes > 0
        ? _timeFromMinutes((task.dueDate.hour * 60) +
            task.dueDate.minute +
            task.estimatedMinutes)
        : null;

    return {
      'task_id': taskCloudId(task),
      'entity_id': task.id,
      'legacy_cloud_id': task.legacyCloudId,
      'title': task.task,
      'done': task.done,
      'description': task.description,
      'due_date': _dateForPayload(task),
      'priority': task.priority,
      'status': task.status,
      'category': task.category,
      'delegated_to': task.delegatedTo,
      'repeat_task': task.repeatTask,
      'repeat_frequency': task.repeatFrequency,
      'recurring_series_id': task.recurringSeriesId,
      'urgent': task.urgent,
      'important': task.important,
      'estimated_minutes': task.estimatedMinutes,
      'hour_slot': task.hourSlot,
      'color_value': task.colorValue,
      'routine_enabled': task.routineEnabled,
      if (task.steps != null)
        'steps': task.steps!.map((step) => step.toMap()).toList(),
      'start_time': startTime,
      if (endTime != null) 'end_time': endTime,
    }..removeWhere((_, value) => value == null);
  }

  static Map<String, dynamic> taskUpdateFields(Task task) => taskToPayload(task)
    ..remove('task_id')
    ..remove('entity_id')
    ..remove('legacy_cloud_id')
    ..addAll({
      'delegated_to': task.delegatedTo,
      'repeat_frequency': task.repeatFrequency,
      'recurring_series_id': task.recurringSeriesId,
      'hour_slot': task.hourSlot,
      if (task.estimatedMinutes == 0) 'end_time': null,
    });

  static String requiredTaskId(Map<String, dynamic> payload) {
    final id = payload['task_id'];
    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('A remote task is missing its task ID.');
    }
    return id;
  }

  static String taskEntityId(Map<String, dynamic> payload) {
    final entityId = payload['entity_id'] ?? requiredTaskId(payload);
    if (entityId is! String || entityId.trim().isEmpty) {
      throw const FormatException('A remote task has an invalid entity ID.');
    }
    return entityId;
  }

  static Task taskFromPayload(Map<String, dynamic> payload, {Task? existing}) {
    final taskId = requiredTaskId(payload);
    final entityId = taskEntityId(payload);
    final localId = existing?.id ?? entityId;

    T field<T>(String key, T fallback) {
      if (!payload.containsKey(key)) return fallback;
      final value = payload[key];
      if (value is T) return value;
      // Some legacy stores encoded integer metadata as strings.
      if (0 is T) {
        final number = value is String
            ? int.tryParse(value)
            : value is num && value.isFinite && value == value.toInt()
                ? value.toInt()
                : null;
        if (number != null && number is T) return number as T;
      }
      throw FormatException('A remote task has an invalid $key field.');
    }

    final title = field<String?>('title', null);
    final duration =
        field('estimated_minutes', existing?.estimatedMinutes ?? 0);
    if (title == null || title.trim().isEmpty || duration < 0) {
      throw const FormatException(
          'A remote task requires a title and valid duration.');
    }
    return Task(
      id: localId,
      legacyCloudId: taskId == localId ? null : taskId,
      magicEstimate: existing?.magicEstimate,
      steps: payload.containsKey('steps')
          ? _decodeSteps(field<List>('steps', const []))
          : existing?.steps,
      task: title.trim(),
      done: field('done', existing?.done ?? false),
      description: field('description', existing?.description ?? ''),
      dueDate: _taskDate(payload, existing?.dueDate),
      priority: field('priority', existing?.priority ?? 'Medium'),
      status: field('status', existing?.status ?? 'Not Started'),
      category: field('category', existing?.category ?? 'Personal'),
      delegatedTo: field('delegated_to', existing?.delegatedTo),
      repeatTask: field('repeat_task', existing?.repeatTask ?? false),
      repeatFrequency: field('repeat_frequency', existing?.repeatFrequency),
      recurringSeriesId:
          field('recurring_series_id', existing?.recurringSeriesId),
      preserveLegacySeries: true,
      urgent: field('urgent', existing?.urgent ?? false),
      important: field('important', existing?.important ?? false),
      estimatedMinutes: duration,
      hourSlot: field('hour_slot', existing?.hourSlot),
      colorValue: field('color_value', existing?.colorValue ?? 0xFF1E88E5),
      routineEnabled:
          field('routine_enabled', existing?.routineEnabled ?? true),
    );
  }

  static final _isoTaskDate = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?:[T ]([01]\d|2[0-3]):([0-5]\d)(?::[0-5]\d(?:\.\d{1,6})?)?(?:Z|[+-](?:[01]\d|2[0-3]):?[0-5]\d)?)?$');
  static final _clock = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$');

  static DateTime _taskDate(Map<String, dynamic> payload, DateTime? existing) {
    final raw = payload['due_date'];
    final startTime = payload['start_time'];
    final clock = startTime is String ? _clock.firstMatch(startTime) : null;
    final endTime = payload['end_time'];
    if (startTime != null && clock == null) {
      throw const FormatException('A remote task has an invalid start time.');
    }
    if (endTime != null && (endTime is! String || !_clock.hasMatch(endTime))) {
      throw const FormatException('A remote task has an invalid end time.');
    }
    if (!payload.containsKey('due_date') && existing != null) {
      // A matched local task supplies the day for a legacy time-only patch.
      if (clock == null) return existing;
      final local = existing.toLocal();
      return DateTime(local.year, local.month, local.day, int.parse(clock[1]!),
          int.parse(clock[2]!));
    }

    final match = raw is String ? _isoTaskDate.firstMatch(raw) : null;
    if (match == null) {
      throw const FormatException('A remote task is missing a valid due date.');
    }
    final year = int.parse(match[1]!);
    final month = int.parse(match[2]!);
    final day = int.parse(match[3]!);
    final calendarDay = DateTime(year, month, day);
    if (year == 0 || calendarDay.month != month || calendarDay.day != day) {
      throw const FormatException(
          'A remote task has an invalid calendar date.');
    }
    if (match[4] == null) {
      return DateTime(
          year,
          month,
          day,
          clock == null ? 0 : int.parse(clock[1]!),
          clock == null ? 0 : int.parse(clock[2]!));
    }
    // Offset timestamps describe an instant. Convert to the display time zone
    // before selecting the task's local calendar bucket.
    return DateTime.parse(raw as String).toLocal();
  }

  static List<TaskStep>? _decodeSteps(Object? value) {
    if (value == null) return null;
    try {
      return (value as List).map((step) {
        final map = (step as Map).cast<String, dynamic>();
        if ((map['id'] as String?)?.trim().isNotEmpty != true ||
            (map['name'] as String?)?.trim().isNotEmpty != true) {
          throw const FormatException(
              'A remote task step requires an ID and name.');
        }
        return TaskStep.fromMap(map);
      }).toList();
    } on TypeError {
      throw const FormatException('A remote task has invalid steps.');
    } on ArgumentError {
      throw const FormatException('A remote task has invalid step durations.');
    }
  }

  static String _slug(String value) {
    final lower = value.trim().toLowerCase();
    final slug = lower
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    return slug.isEmpty ? 'task' : slug;
  }

  static String _timeFromDate(DateTime date) {
    return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  static String _dateForPayload(Task task) {
    final date = task.dueDate;
    final iso = date.toIso8601String();
    // The app represents tasks without a specific time as local midnight.
    if (date.isUtc ||
        (date.hour == 0 && date.minute == 0 && task.hourSlot == null)) {
      return iso;
    }
    final offset = date.timeZoneOffset.inMinutes;
    final sign = offset < 0 ? '-' : '+';
    return '$iso$sign${_timeFromMinutes(offset.abs())}';
  }

  static String _timeFromMinutes(int minutes) {
    final normalized = minutes % (24 * 60);
    return '${(normalized ~/ 60).toString().padLeft(2, '0')}:${(normalized % 60).toString().padLeft(2, '0')}';
  }

  static void _ensureSuccess(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final recovery = response.headers['x-momentum-task-recovery'];
      final hasRecovery = response.statusCode == 413 &&
          recovery != null &&
          recovery.length <= 256 &&
          RegExp(r'^(oid-[a-f0-9]{24}|str-[A-Za-z0-9_-]+={0,2})$')
                  .firstMatch(recovery)
                  ?.end ==
              recovery.length;
      throw ApiException(response.statusCode,
          retryAfter: _retryAfter(response.headers['retry-after']),
          recoveryReference: hasRecovery ? recovery : null);
    }
  }

  static Duration? _retryAfter(String? header) {
    if (header == null) return null;
    final value = header.trim();
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) {
      // Keep a valid but very long server delay in the manual retry range.
      return Duration(seconds: seconds.clamp(0, 86400));
    }
    final match = RegExp(
      r'^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}:\d{2}:\d{2}) GMT$',
    ).firstMatch(value);
    if (match == null) return null;
    const months = 'Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec';
    final index = months.split(' ').indexOf(match[2]!);
    if (index < 0) return null;
    final month = (index + 1).toString().padLeft(2, '0');
    final date =
        DateTime.tryParse('${match[3]}-$month-${match[1]}T${match[4]}Z');
    if (date == null) return null;
    final remaining = date.difference(DateTime.now().toUtc());
    return remaining.isNegative ? Duration.zero : remaining;
  }
}

class ApiException implements Exception {
  ApiException(this.statusCode, {this.retryAfter, this.recoveryReference});

  final int statusCode;
  final Duration? retryAfter;
  final String? recoveryReference;

  @override
  String toString() => 'ApiException($statusCode)';
}

enum SyncFailureCategory {
  payloadTooLarge,
  timeout,
  connectivity,
  certificate,
  invalidResponse,
  authentication,
  authorization,
  request,
  notFound,
  conflict,
  rateLimited,
  server,
  unexpected,
}

SyncFailureCategory syncFailureCategory(Object error) => switch (error) {
      WebSocketChannelException(inner: TimeoutException()) =>
        SyncFailureCategory.timeout,
      WebSocketChannelException(:final inner)
          when inner != null && isSyncTlsFailure(inner) =>
        SyncFailureCategory.certificate,
      WebSocketChannelException() => SyncFailureCategory.connectivity,
      TimeoutException() ||
      ApiException(statusCode: 408) =>
        SyncFailureCategory.timeout,
      _ when isSyncTlsFailure(error) => SyncFailureCategory.certificate,
      http.ClientException() => SyncFailureCategory.connectivity,
      _ when isSyncNetworkFailure(error) => SyncFailureCategory.connectivity,
      FormatException() => SyncFailureCategory.invalidResponse,
      ApiException(statusCode: 400 || 422) => SyncFailureCategory.request,
      ApiException(statusCode: 401) => SyncFailureCategory.authentication,
      ApiException(statusCode: 403) => SyncFailureCategory.authorization,
      ApiException(statusCode: 404) => SyncFailureCategory.notFound,
      ApiException(statusCode: 409) => SyncFailureCategory.conflict,
      ApiException(statusCode: 413) => SyncFailureCategory.payloadTooLarge,
      ApiException(statusCode: 429) => SyncFailureCategory.rateLimited,
      ApiException(:final statusCode) when statusCode >= 500 =>
        SyncFailureCategory.server,
      ApiException() => SyncFailureCategory.invalidResponse,
      _ => SyncFailureCategory.unexpected,
    };
