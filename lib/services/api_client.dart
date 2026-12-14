import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/task_model.dart';
import '../models/task_step.dart';

class ApiClient {
  ApiClient({
    this.baseUrl = 'https://api.momentum.com',
    required this.accessToken,
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client();

  final String baseUrl;
  final String accessToken;
  final http.Client _httpClient;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $accessToken',
      };

  Future<String> fetchOwner() async {
    final response = await _httpClient.get(
      Uri.parse('$baseUrl/sync/session'),
      headers: _headers,
    );
    _ensureSuccess(response);
    final owner = (jsonDecode(response.body) as Map)['user_id'];
    if (owner is! String || owner.trim().isEmpty) {
      throw const FormatException('The server did not return a sync owner.');
    }
    return owner;
  }

  Future<List<Map<String, dynamic>>> fetchTasks() async {
    final response = await _httpClient.get(
      Uri.parse('$baseUrl/tasks'),
      headers: _headers,
    );
    _ensureSuccess(response);
    final decoded = jsonDecode(response.body) as List<dynamic>;
    return decoded
        .cast<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
  }

  Future<Map<String, dynamic>> createTask(Task task) async {
    final response = await _httpClient.post(
      Uri.parse('$baseUrl/tasks'),
      headers: _headers,
      body: jsonEncode(taskToPayload(task)),
    );
    _ensureSuccess(response);
    return (jsonDecode(response.body) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> updateTask(Task task) async {
    final taskId = taskCloudId(task);
    final response = await _httpClient.put(
      _taskUri(taskId),
      headers: _headers,
      body: jsonEncode(taskToPayload(task)..remove('task_id')),
    );
    _ensureSuccess(response);
    return (jsonDecode(response.body) as Map).cast<String, dynamic>();
  }

  Future<void> deleteTask(Task task) async {
    final response = await _httpClient.delete(
      _taskUri(taskCloudId(task))
          .replace(queryParameters: {'entity_id': task.id}),
      headers: _headers,
    );
    _ensureSuccess(response);
  }

  Future<Map<String, dynamic>> updateTaskTime({
    required String taskId,
    required String title,
    required String startTime,
    required String endTime,
  }) async {
    final response = await _httpClient.put(
      _taskUri(taskId),
      headers: _headers,
      body: jsonEncode({
        'title': title,
        'start_time': startTime,
        'end_time': endTime,
        'status': 'scheduled',
      }),
    );
    _ensureSuccess(response);
    return (jsonDecode(response.body) as Map).cast<String, dynamic>();
  }

  Future<Map<String, dynamic>> completeTask(String taskId) async {
    final response = await _httpClient.put(
      _taskUri(taskId),
      headers: _headers,
      body: jsonEncode({
        'status': 'completed',
        'done': true,
      }),
    );
    _ensureSuccess(response);
    return (jsonDecode(response.body) as Map).cast<String, dynamic>();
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
      'due_date': task.dueDate.toIso8601String(),
      'priority': task.priority,
      'status': task.status,
      'category': task.category,
      'delegated_to': task.delegatedTo,
      'repeat_task': task.repeatTask,
      'repeat_frequency': task.repeatFrequency,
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

  static String requiredTaskId(Map<String, dynamic> payload) {
    final id = payload['task_id'];
    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('A remote task is missing its task ID.');
    }
    return id;
  }

  static Task taskFromPayload(Map<String, dynamic> payload) {
    final taskId = requiredTaskId(payload);
    final entityId = payload['entity_id'] ?? taskId;
    final dueDateText = payload['due_date'];
    final dueDate =
        dueDateText is String ? DateTime.tryParse(dueDateText) : null;
    final title = payload['title'];
    if (entityId is! String ||
        entityId.trim().isEmpty ||
        title is! String ||
        title.trim().isEmpty ||
        dueDate == null) {
      throw const FormatException(
          'A remote task is missing a valid identity, title or due date.');
    }

    return Task(
      id: entityId,
      legacyCloudId: taskId == entityId ? null : taskId,
      steps: _decodeSteps(payload['steps']),
      task: title.trim(),
      done: payload['done'] == true,
      description: payload['description']?.toString() ?? '',
      dueDate: dueDate,
      priority: payload['priority']?.toString() ?? 'Medium',
      status: payload['status']?.toString() ?? 'Not Started',
      category: payload['category']?.toString() ?? 'Personal',
      delegatedTo: payload['delegated_to']?.toString(),
      repeatTask: payload['repeat_task'] == true,
      repeatFrequency: payload['repeat_frequency']?.toString(),
      urgent: payload['urgent'] == true,
      important: payload['important'] == true,
      estimatedMinutes: _intFromPayload(payload['estimated_minutes']),
      hourSlot: payload['hour_slot'] == null
          ? null
          : _intFromPayload(payload['hour_slot']),
      colorValue: _intFromPayload(payload['color_value'], fallback: 0xFF1E88E5),
      routineEnabled: payload['routine_enabled'] != false,
    );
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

  static int _intFromPayload(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  static String _timeFromMinutes(int minutes) {
    final normalized = minutes.clamp(0, 24 * 60 - 1).toInt();
    return '${(normalized ~/ 60).toString().padLeft(2, '0')}:${(normalized % 60).toString().padLeft(2, '0')}';
  }

  static void _ensureSuccess(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, response.body);
    }
  }
}

class ApiException implements Exception {
  ApiException(this.statusCode, this.body);

  final int statusCode;
  final String body;

  @override
  String toString() => 'ApiException($statusCode)';
}
