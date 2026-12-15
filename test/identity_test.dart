import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

const rejectedToken = (
  401,
  {
    'error': {'code': 'identity_token_invalid', 'message': 'x'},
  },
  <String, String>{},
);

void main() {
  test('attaches user_id and the token while the token is fresh', () async {
    final h = harness();
    final issued = token('user-1', nowSeconds + 3600);
    h.sdk
      ..setConsent(analytics: true)
      ..identify('user-1', token: issued, traits: {'plan': 'pro'})
      ..track('purchase');
    await h.sdk.flush();
    final body = h.calls.last.body;
    expect(body['identity_token'], issued);
    final batch = h.calls.last.batch.cast<Map<String, dynamic>>();
    expect(batch.where((item) => item['user_id'] == 'user-1'), hasLength(2));
    expect(batch.first['traits'], {'plan': 'pro'});
    expect(
      batch.every((item) => item['anonymous_id'] == h.sdk.anonymousId),
      isTrue,
    );
    h.sdk.dispose();
  });

  test('keeps the token in memory until consent, then persists it', () async {
    final storage = RecordingStorage();
    final h = harness(storage: storage);
    final issued = token('user-1', nowSeconds + 3600);
    h.sdk.identify('user-1', token: issued);
    await h.sdk.flush();
    expect(storage.values.containsKey('msgmcp:tok'), isFalse);
    h.sdk.setConsent(analytics: true);
    await h.sdk.flush();
    expect(storage.values['msgmcp:tok'], issued);
    h.sdk.dispose();
  });

  test('refuses a token for another subject or an expired token', () async {
    final h = harness();
    h.sdk
      ..identify('user-1', token: token('user-2', nowSeconds + 3600))
      ..identify('user-1', token: token('user-1', nowSeconds + 10));
    await h.sdk.flush();
    expect(h.codes, [
      'identity_token_subject_mismatch',
      'identity_token_not_sendable',
    ]);
    expect(h.sdk.queued, 0);
    h.sdk.dispose();
  });

  test('strips user_id and traits once the token expires', () async {
    final h = harness();
    h.sdk
      ..identify(
        'user-1',
        token: token('user-1', nowSeconds + 120),
        traits: {'plan': 'pro'},
      )
      ..track('later');
    await h.sdk.flush();
    h.clock.now += 100000;
    h.sdk.setConsent(analytics: true);
    await h.sdk.flush();
    final call = h.calls.first;
    expect(call.body.containsKey('identity_token'), isFalse);
    final batch = call.batch.cast<Map<String, dynamic>>();
    expect([for (final item in batch) item['type']], ['track', 'identify']);
    expect(
      batch.any(
        (item) => item.containsKey('user_id') || item.containsKey('traits'),
      ),
      isFalse,
    );
    h.sdk.dispose();
  });

  test(
    'forgets a rejected token and re-sends the items anonymously once',
    () async {
      final storage = RecordingStorage({'msgmcp:consent': 'granted'});
      final h = harness(storage: storage, answers: [rejectedToken, 200]);
      h.sdk
        ..identify(
          'user-1',
          token: token('user-1', nowSeconds + 3600),
          traits: {'plan': 'pro'},
        )
        ..track('purchase');
      await h.sdk.flush();
      expect(h.calls, hasLength(2));
      expect(h.calls[0].body['identity_token'], isNotNull);
      expect(h.calls[1].body.containsKey('identity_token'), isFalse);
      expect(
        [for (final item in h.calls[1].batch) (item as Map)['event']],
        ['purchase'],
      );
      expect((h.calls[1].batch.single as Map).containsKey('user_id'), isFalse);
      expect(storage.values.containsKey('msgmcp:tok'), isFalse);
      expect(h.codes, ['identity_token_rejected']);
      h.sdk.dispose();
    },
  );

  test('drops items rejected a second time instead of looping', () async {
    final h = harness(answers: [rejectedToken]);
    h.sdk.setConsent(analytics: true);
    await h.sdk.flush();
    h.calls.clear();
    h.sdk
      ..identify('user-1', token: token('user-1', nowSeconds + 3600))
      ..track('purchase');
    // The stripped identify says nothing and is dropped; the stripped track fails again.
    await h.sdk.flush();
    expect(h.calls, hasLength(2));
    expect(h.sdk.queued, 0);
    h.sdk.dispose();
  });

  test(
    'reset starts a new anonymous identity and forgets the token and queue',
    () async {
      final storage = RecordingStorage({'msgmcp:consent': 'granted'});
      final h = harness(storage: storage, flushAt: 100);
      h.sdk.identify('user-1', token: token('user-1', nowSeconds + 3600));
      await h.sdk.ready;
      final before = h.sdk.anonymousId;
      h.sdk
        ..reset()
        ..track('after.logout');
      await h.sdk.flush();
      expect(h.sdk.anonymousId, isNot(before));
      expect(storage.values['msgmcp:aid'], h.sdk.anonymousId);
      expect(storage.values.containsKey('msgmcp:tok'), isFalse);
      final item = h.calls.single.batch.single as Map<String, dynamic>;
      expect(item['event'], 'after.logout');
      expect(item['anonymous_id'], h.sdk.anonymousId);
      expect(item.containsKey('user_id'), isFalse);
      h.sdk.dispose();
    },
  );
}
