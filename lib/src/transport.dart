import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// One CIG04 answer. Status 0 means the request never got one (offline, DNS, timeout).
class SendResult {
  const SendResult(
    this.status, {
    this.code,
    this.retryAfterMs = 0,
    this.rejected = const [],
  });

  final int status;
  final String? code;
  final double retryAfterMs;

  /// Per-item rejections of a 2xx answer as (index, code); those items are gone either way.
  final List<(int, String)> rejected;

  /// x-sdk-guidance.retry_statuses: network failures, 5xx and a time-bound 429.
  /// profile_cap_reached is a 429 no amount of waiting lifts, so it is final.
  bool get retryable => status == 429
      ? code != 'profile_cap_reached'
      : status == 0 || status >= 500;
}

/// Posts [body] as application/json with the app id header the server checks against the
/// key's allowed_app_ids.
Future<SendResult> post(
  http.Client client,
  Uri url,
  String appId,
  String body,
  Duration timeout,
) async {
  final http.Response response;
  try {
    response = await client
        .post(
          url,
          headers: {'Content-Type': 'application/json', 'Msgmcp-App-Id': appId},
          body: utf8.encode(body),
        )
        .timeout(timeout);
  } catch (_) {
    // Every transport failure (socket, TLS, timeout) is retried the same way.
    return const SendResult(0);
  }
  Object? answer;
  try {
    answer = jsonDecode(utf8.decode(response.bodyBytes));
  } on FormatException {
    answer = null;
  }
  final error = answer is Map ? answer['error'] : null;
  final code =
      error is Map && error['code'] is String ? error['code'] as String : null;
  final rejected = <(int, String)>[];
  final list = answer is Map ? answer['rejected'] : null;
  if (list is List) {
    for (final entry in list) {
      if (entry is Map && entry['code'] is String && entry['index'] is num) {
        rejected.add((
          (entry['index'] as num).toInt(),
          entry['code'] as String,
        ));
      }
    }
  }
  final retryAfter =
      double.tryParse(response.headers['retry-after']?.trim() ?? '') ?? 0;
  return SendResult(
    response.statusCode,
    code: code,
    retryAfterMs: retryAfter > 0 ? retryAfter * 1000 : 0,
    rejected: rejected,
  );
}
