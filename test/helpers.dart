import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:messagio/messagio.dart';

const key = 'pk_0123456789abcdef0123456789abcdef';
const appId = 'com.example.shop';
final now0 = DateTime.utc(2026, 10, 4).millisecondsSinceEpoch;

/// Reads a vendored copy of contracts/v1/crm-vectors (kept in sync by
/// scripts/check-crm-vectors.sh).
Map<String, dynamic> vectors(String name) =>
    jsonDecode(File('test/vectors/$name.json').readAsStringSync())
        as Map<String, dynamic>;

class Call {
  Call(this.url, this.headers, this.body);
  final Uri url;
  final Map<String, String> headers;
  final Map<String, dynamic> body;
  List<dynamic> get batch => body['batch'] as List<dynamic>;
}

/// An answer: an int status, an Exception to throw, or (status, body, headers).
typedef Answer = Object;

/// Answers with the queued responses in order (the last one repeats) and records requests.
class FakeServer {
  FakeServer(List<Answer> answers) : _answers = [...answers];
  final List<Answer> _answers;
  final calls = <Call>[];

  late final http.Client client = MockClient((request) async {
    calls.add(
      Call(
        request.url,
        request.headers,
        jsonDecode(request.body) as Map<String, dynamic>,
      ),
    );
    final next = _answers.length > 1
        ? _answers.removeAt(0)
        : (_answers.isEmpty ? 200 : _answers.first);
    if (next is Exception) throw next;
    if (next is int) return http.Response('', next);
    final (status, body, headers) = next as (int, Object?, Map<String, String>);
    return http.Response(
      body == null ? '' : jsonEncode(body),
      status,
      headers: headers,
    );
  });
}

/// Fires scheduled work by hand as the fake clock moves.
class FakeScheduler implements MsgmcpScheduler {
  FakeScheduler(this.clock);
  final Clock clock;
  final tasks = <(int, void Function())>[];

  @override
  void Function() schedule(Duration delay, void Function() work) {
    final task = (clock.now + delay.inMilliseconds, work);
    tasks.add(task);
    return () => tasks.remove(task);
  }

  /// Moves the clock forward and runs every task that came due, then lets them settle.
  Future<void> advance(int ms) async {
    final until = clock.now + ms;
    while (true) {
      final due = tasks.where((task) => task.$1 <= until).toList()
        ..sort((a, b) => a.$1.compareTo(b.$1));
      if (due.isEmpty) break;
      tasks.remove(due.first);
      clock.now = due.first.$1;
      due.first.$2();
      await pump();
    }
    clock.now = until;
    await pump();
  }
}

class Clock {
  Clock(this.now);
  int now;
}

/// Lets queued microtasks and the client's command chain run.
Future<void> pump() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

class RecordingStorage extends MemoryStorage {
  RecordingStorage([Map<String, String> initial = const {}]) {
    values.addAll(initial);
  }
  final writes = <String>[];

  @override
  Future<void> write(String key, String value) {
    writes.add(key);
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    writes.add('-$key');
    return super.delete(key);
  }
}

class Harness {
  Harness(this.sdk, this.clock, this.scheduler, this.server, this.diagnostics);
  final MsgmcpCdp sdk;
  final Clock clock;
  final FakeScheduler scheduler;
  final FakeServer server;
  final List<MsgmcpDiagnostic> diagnostics;
  List<Call> get calls => server.calls;
  List<String> get codes => [
        for (final diagnostic in diagnostics) diagnostic.code,
      ];
}

Harness harness({
  List<Answer> answers = const [200],
  MsgmcpStorage? storage,
  int flushAt = 20,
  int maxQueueItems = 500,
  bool productAnalytics = false,
  String Function()? uuid,
  String? appBuild,
  String platform = 'android',
  void Function(MsgmcpDiagnostic)? onDiagnostic,
}) {
  var counter = 0;
  final clock = Clock(now0);
  final scheduler = FakeScheduler(clock);
  final server = FakeServer(answers);
  final diagnostics = <MsgmcpDiagnostic>[];
  final sdk = MsgmcpCdp(
    MsgmcpConfig(
      publishableKey: key,
      appId: appId,
      endpoint: Uri.parse('https://ingest.test/'),
      appVersion: '1.4.0',
      appBuild: appBuild,
      platform: platform,
      osVersion: '15',
      locale: 'ko-KR',
      timezone: 'Asia/Seoul',
      flushAt: flushAt,
      maxQueueItems: maxQueueItems,
      productAnalytics: productAnalytics,
      storage: storage ?? MemoryStorage(),
      onDiagnostic: onDiagnostic ?? diagnostics.add,
      httpClient: server.client,
      scheduler: scheduler,
      now: () => clock.now,
      random: () => 0,
      uuid: uuid ??
          () =>
              '00000000-0000-4000-8000-${(++counter).toString().padLeft(12, '0')}',
    ),
    flushOnBackground: false,
  );
  return Harness(sdk, clock, scheduler, server, diagnostics);
}

/// An HS256 identity token signed with a test secret, as a customer's backend would.
String token(String sub, int exp, [String secret = 'msk_id_test']) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final signing = '${part({
        'alg': 'HS256',
        'kid': 'ik_00000000000000a1'
      })}.${part({'wid': 'ws', 'sub': sub, 'iat': exp - 3600, 'exp': exp})}';
  final signature = base64Url
      .encode(
        Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(signing)).bytes,
      )
      .replaceAll('=', '');
  return '$signing.$signature';
}

int get nowSeconds => now0 ~/ 1000;
