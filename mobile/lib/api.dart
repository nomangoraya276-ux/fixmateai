import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:firebase_core/firebase_core.dart';
import 'package:http/http.dart' as http;

typedef Json = Map<String, dynamic>;

class ApiException implements Exception {
  const ApiException(this.message, {this.offline = false, this.status});
  final String message;

  /// True when the server could not be reached, so reconnecting may help.
  final bool offline;
  final int? status;
}

bool isOffline(Object error) => error is ApiException && error.offline;

class AccountAccess {
  const AccountAccess(this.tier, this.screenshotAccess, this.maxAttempts);
  final String tier;
  final bool screenshotAccess;
  final int maxAttempts;

  String get label => switch (tier) {
    'evaluator' => 'Evaluator',
    'premium' => 'Premium',
    _ => 'Free',
  };
}

class SessionSummary {
  SessionSummary(Json json)
    : id = json['id'] as String,
      title = json['title'] as String,
      status = json['status'] as String,
      updatedAt = DateTime.parse(json['updated_at'] as String),
      attemptCount = json['attempt_count'] as int;

  final String id;
  final String title;
  final String status;
  final DateTime updatedAt;
  final int attemptCount;
}

class HistoryFilter {
  const HistoryFilter({this.category, this.status, this.query = ''});
  final String? category;
  final String? status;
  final String query;

  bool get isEmpty => category == null && status == null && query.isEmpty;

  Json toJson() => {
    if (category != null) 'category': category,
    if (status != null) 'status': status,
    if (query.isNotEmpty) 'query': query,
  };
}

class HistoryPage {
  HistoryPage(Json json)
    : items = (json['items'] as List)
          .cast<Json>()
          .map(SessionSummary.new)
          .toList(),
      nextCursor = json['next_cursor'] as String?;

  final List<SessionSummary> items;
  final String? nextCursor;
}

class ActivityEvent {
  ActivityEvent(Json json)
    : message = json['message'] as String,
      at = DateTime.parse(json['at'] as String);

  final String message;
  final DateTime at;
}

class DiagnosisResult {
  DiagnosisResult(Json json)
    : category = json['category'] as String,
      summary = json['summary'] as String,
      steps = (json['steps'] as List).cast<String>(),
      verification = json['verification'] as String,
      screenshotObservations = json['screenshot_observations'] as String;

  final String category;
  final String summary;
  final List<String> steps;
  final String verification;
  final String screenshotObservations;
}

class Attempt {
  Attempt(Json json)
    : number = json['number'] as int,
      status = json['status'] as String,
      feedback = json['feedback'] as String,
      failure = json['failure'] as String?,
      result = json['result'] == null
          ? null
          : DiagnosisResult(json['result'] as Json),
      checkedSteps = {...(json['checked_steps'] as List? ?? []).cast<int>()},
      events = (json['events'] as List)
          .cast<Json>()
          .map(ActivityEvent.new)
          .toList();

  final int number;
  final String status;
  final String feedback;
  final String? failure;
  final DiagnosisResult? result;
  final Set<int> checkedSteps;
  final List<ActivityEvent> events;
}

class TroubleshootingSession {
  TroubleshootingSession(Json json)
    : problem = json['problem'] as String,
      status = json['status'] as String,
      resolutionFeedback = json['resolution_feedback'] as String? ?? '',
      attempts = (json['attempts'] as List)
          .cast<Json>()
          .map(Attempt.new)
          .toList();

  final String problem;
  final String status;
  final String resolutionFeedback;
  final List<Attempt> attempts;

  bool get running => status == 'running';
  Attempt? get latest => attempts.lastOrNull;
}

abstract interface class TroubleshootingApi {
  Future<AccountAccess> profile();
  Future<HistoryPage> history({
    String? after,
    HistoryFilter filter = const HistoryFilter(),
  });
  Future<TroubleshootingSession> create(String id, String problem);
  Future<TroubleshootingSession> get(String id);
  Future<void> delete(String id);
  Future<TroubleshootingSession> check(String id, int number, Set<int> steps);
  Future<TroubleshootingSession> attempt(
    String id,
    int number,
    String feedback,
    Uint8List? screenshot,
  );
  Future<TroubleshootingSession> resolve(
    String id,
    int number,
    String feedback,
  );
}

class FixMateApi implements TroubleshootingApi {
  FixMateApi(this.baseUrl, this.getToken, {http.Client? client})
    : _client = client ?? http.Client();

  final Uri baseUrl;
  final Future<String?> Function() getToken;
  final http.Client _client;

  void close() => _client.close();

  static const _unreachable = ApiException(
    'FixMate AI is unreachable. Check your connection and try again.',
    offline: true,
  );

  Future<Json> _send(
    String method,
    String path, {
    Json? body,
    String? after,
  }) async {
    try {
      final token = await getToken();
      if (token == null) {
        throw const ApiException('Sign in again to continue.');
      }
      final root = baseUrl.toString().replaceFirst(RegExp(r'/+$'), '');
      final uri = Uri.parse('$root/v1/$path')
          .replace(queryParameters: after == null ? null : {'after': after});
      final headers = {
        'Authorization': 'Bearer $token',
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
      };
      final response =
          await switch (method) {
            'GET' => _client.get(uri, headers: headers),
            'DELETE' => _client.delete(uri, headers: headers),
            'POST' => _client.post(
              uri,
              headers: headers,
              body: jsonEncode(body),
            ),
            _ => _client.put(uri, headers: headers, body: jsonEncode(body)),
          }.timeout(
            path.contains('/attempts/') && !path.endsWith('/resolution')
                ? const Duration(seconds: 150)
                : const Duration(
                    seconds: 90,
                  ), // A sleeping free host wakes slowly.
          );
      if (response.statusCode >= 400) {
        String? detail;
        try {
          final payload = jsonDecode(utf8.decode(response.bodyBytes)) as Json;
          if (payload['detail'] is String) detail = payload['detail'] as String;
        } on Object {
          // Hosting proxies may return plain text or HTML.
        }
        throw ApiException(
          detail ?? 'Request failed (${response.statusCode}). Try again.',
          offline: response.statusCode >= 502,
          status: response.statusCode,
        );
      }
      if (response.statusCode == 204) return {};
      return jsonDecode(utf8.decode(response.bodyBytes)) as Json;
    } on TimeoutException {
      throw const ApiException(
        'The server took too long to respond. Refresh the session to check its status.',
        offline: true,
      );
    } on http.ClientException {
      throw _unreachable;
    } on IOException {
      throw _unreachable;
    } on FirebaseException catch (failure) {
      if (failure.code == 'network-request-failed') throw _unreachable;
      throw const ApiException('Sign in again to continue.');
    } on FormatException {
      throw const ApiException('The server returned an invalid response.');
    }
  }

  @override
  Future<AccountAccess> profile() async {
    final json = await _send('GET', 'me');
    return AccountAccess(
      json['tier'] as String,
      json['screenshot_access'] as bool,
      json['max_attempts'] as int,
    );
  }

  @override
  Future<HistoryPage> history({
    String? after,
    HistoryFilter filter = const HistoryFilter(),
  }) async => HistoryPage(
    filter.isEmpty
        ? await _send('GET', 'sessions', after: after)
        : await _send(
            'POST',
            'sessions/search',
            body: {...filter.toJson(), 'after': ?after},
          ),
  );

  @override
  Future<TroubleshootingSession> create(String id, String problem) async =>
      TroubleshootingSession(
        await _send('PUT', 'sessions/$id', body: {'problem': problem}),
      );

  @override
  Future<TroubleshootingSession> get(String id) async =>
      TroubleshootingSession(await _send('GET', 'sessions/$id'));

  @override
  Future<TroubleshootingSession> check(
    String id,
    int number,
    Set<int> steps,
  ) async => TroubleshootingSession(
    await _send(
      'PUT',
      'sessions/$id/attempts/$number/checklist',
      body: {'checked': steps.toList()..sort()},
    ),
  );

  @override
  Future<void> delete(String id) async {
    await _send('DELETE', 'sessions/$id');
  }

  @override
  Future<TroubleshootingSession> attempt(
    String id,
    int number,
    String feedback,
    Uint8List? screenshot,
  ) async => TroubleshootingSession(
    await _send(
      'PUT',
      'sessions/$id/attempts/$number',
      body: {
        'feedback': feedback,
        if (screenshot != null) 'screenshot': base64Encode(screenshot),
      },
    ),
  );

  @override
  Future<TroubleshootingSession> resolve(
    String id,
    int number,
    String feedback,
  ) async => TroubleshootingSession(
    await _send(
      'PUT',
      'sessions/$id/attempts/$number/resolution',
      body: {'feedback': feedback},
    ),
  );
}

String newSessionId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

String errorMessage(Object error) =>
    error is ApiException ? error.message : 'Something went wrong. Try again.';

String statusLabel(String status) => switch (status) {
  'active' => 'In progress',
  'running' => 'Diagnosing',
  'resolved' => 'Resolved',
  'exhausted' => 'Attempt limit',
  'unsupported' => 'Out of scope',
  _ => 'Draft',
};

String categoryLabel(String category) => switch (category) {
  'network' => 'Network',
  'software' => 'Software',
  'operating_system' => 'Operating system',
  _ => 'Out of scope',
};
