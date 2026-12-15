import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:messagio/src/rules/batching.dart';
import 'package:messagio/src/rules/identity_token.dart';
import 'package:messagio/src/rules/json_writer.dart';
import 'package:messagio/src/rules/timestamp.dart';
import 'package:messagio/src/rules/validator.dart';

import 'helpers.dart';

List<Map<String, dynamic>> cases(Map<String, dynamic> doc, String key) =>
    (doc[key] as List<dynamic>).cast<Map<String, dynamic>>();

void main() {
  test('event names', () {
    for (final c in cases(vectors('event-name'), 'cases')) {
      expect(
        isValidEventName(c['name']),
        c['valid'],
        reason: c['name'] as String,
      );
    }
  });

  test('batch payload items in precedence order and PII hints', () {
    final doc = vectors('batch-payload');
    for (final c in cases(doc, 'cases')) {
      final code = validateItem(
        c['item'],
        client: c['mode'] == 'client',
        hasToken: c['identity_token'] == true,
      );
      expect(code, c['expected'], reason: c['name'] as String);
    }
    for (final c in cases(doc, 'pii_hints')) {
      expect(
        piiHint(c['key'] as String),
        c['hint'],
        reason: c['key'] as String,
      );
    }
  });

  test('clock skew', () {
    for (final c in cases(vectors('clock-skew'), 'cases')) {
      final sent = c['sent_at'] as String?;
      final result = adjustClock(
        parseTimestamp(c['received_at'] as String)!,
        sent == null ? null : parseTimestamp(sent),
        parseTimestamp(c['timestamp'] as String)!,
      );
      expect(result.outcome, c['outcome'], reason: c['name'] as String);
      expect(
        result.at == null ? null : formatTimestamp(result.at!),
        c['expected_timestamp'],
        reason: c['name'] as String,
      );
      expect(result.adjusted, c['clock_adjusted'], reason: c['name'] as String);
    }
  });

  test('split', () {
    for (final c in cases(vectors('split'), 'cases')) {
      final limits = c['limits'] as Map<String, dynamic>;
      final result = splitBatch(
        (c['sizes'] as List<dynamic>).cast<int>(),
        limits['max_items'] as int,
        limits['max_bytes'] as int,
        limits['overhead'] as int,
      );
      final expected = c['expected'] as Map<String, dynamic>;
      expect(result.chunks, expected['chunks'], reason: c['name'] as String);
      expect(
        result.oversize,
        expected['oversize'],
        reason: c['name'] as String,
      );
    }
  });

  test('identity token inspection', () {
    for (final c in cases(vectors('identity-token'), 'client_sendable')) {
      final info = inspectIdentityToken(c['token'], c['now'] as num);
      expect(
        [info.sendable, info.sub, info.exp],
        [c['sendable'], c['sub'], c['exp']],
        reason: c['name'] as String,
      );
    }
  });

  test('sign vectors match HMAC-SHA256 over the first two segments', () {
    final doc = vectors('identity-token');
    final secrets = doc['secrets'] as Map<String, dynamic>;
    for (final c in cases(doc, 'sign')) {
      final parts = (c['token'] as String).split('.');
      final mac = Hmac(
        sha256,
        utf8.encode(secrets[c['secret_kid']] as String),
      ).convert(utf8.encode('${parts[0]}.${parts[1]}'));
      expect(
        parts[2],
        base64Url.encode(mac.bytes).replaceAll('=', ''),
        reason: c['name'] as String,
      );
    }
  });

  test('the example client batch serialises like JSON.stringify', () {
    final example = (vectors('batch-payload')['examples']
        as Map<String, dynamic>)['client_batch'];
    expect(jsonStringify(example), jsonEncode(example));
    expect(
      jsonStringify({
        'n': 1.0,
        'm': -0.0,
        'big': 1e21,
        'small': 1.5e-7,
        'ctl': '\u0001\n',
        'lone': '\ud800',
      }),
      r'{"n":1,"m":0,"big":1e+21,"small":1.5e-7,"ctl":"\u0001\n","lone":"\ud800"}',
    );
  });

  test('timestamps follow the reference parser', () {
    expect(
      parseTimestamp('2026-02-31T00:00:00Z'),
      DateTime.utc(2026, 3, 3).millisecondsSinceEpoch,
    );
    expect(
      parseTimestamp('2026-10-04T24:00:00Z'),
      DateTime.utc(2026, 10, 5).millisecondsSinceEpoch,
    );
    expect(parseTimestamp('2026-10-04T24:00:01Z'), isNull);
    expect(parseTimestamp('2026-10-04T00:00:00.5Z'), now0 + 500);
    expect(parseTimestamp('2026-13-04T00:00:00Z'), isNull);
    expect(parseTimestamp('2026-10-04 00:00:00Z'), isNull);
  });

  test('backoff caps at sixty seconds', () {
    expect(backoffDelay(0, 0), 500);
    expect(backoffDelay(0, 1), 1000);
    expect(backoffDelay(10, 1), 60000);
    expect(backoffDelay(1, 0, 90000), 60000);
  });
}
