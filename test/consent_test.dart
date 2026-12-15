import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:messagio/messagio.dart';

import 'helpers.dart';

void main() {
  test('keeps events in memory only while consent is pending', () async {
    final storage = RecordingStorage();
    final h = harness(storage: storage);
    for (var i = 0; i < 25; i++) {
      h.sdk.track('page.view');
    }
    await h.sdk.flush();
    await h.scheduler.advance(6000);
    expect(h.calls, isEmpty);
    expect(storage.writes, isEmpty);
    expect(h.sdk.consent, MsgmcpConsent.pending);
    expect(h.sdk.queued, 25);
    h.sdk.dispose();
  });

  test(
    'granting persists, adds a consent identify and sends with the app id header',
    () async {
      final storage = RecordingStorage();
      final h = harness(storage: storage, appBuild: '88');
      h.sdk.track('signup', properties: {'plan': 'pro', 'price': 12000.0});
      h.sdk.setConsent(analytics: true, marketingOptOut: true);
      await h.sdk.flush();
      expect(h.calls, hasLength(1));
      final call = h.calls.single;
      expect(call.url.toString(), 'https://ingest.test/v1/client/batch?k=$key');
      expect(call.headers['Msgmcp-App-Id'], appId);
      expect(call.headers['Content-Type'], startsWith('application/json'));
      expect(call.body['sent_at'], '2026-10-04T00:00:00.000Z');
      final track = call.batch[0] as Map<String, dynamic>;
      expect(track['properties'], {'plan': 'pro', 'price': 12000});
      expect(track['timestamp'], '2026-10-04T00:00:00.000Z');
      expect(track['context'], {
        'library': {'name': 'msgmcp-android', 'version': '0.1.0+flutter'},
        'app': {'id': appId, 'version': '1.4.0', 'build': '88'},
        'os': {'name': 'Android', 'version': '15'},
        'locale': 'ko-KR',
        'timezone': 'Asia/Seoul',
      });
      expect(
        call.batch[1],
        containsPair('consent', {
          'analytics': 'GRANTED',
          'marketing': 'DENIED',
        }),
      );
      expect(storage.values['msgmcp:q'], '[]');
      expect(storage.values['msgmcp:consent'], 'granted');
      expect(storage.values['msgmcp:aid'], h.sdk.anonymousId);
      h.sdk.dispose();
    },
  );

  test(
    'sends the consent identify once, and again only for a marketing opt-out',
    () async {
      final h = harness();
      h.sdk
        ..setConsent(analytics: true)
        ..setConsent(analytics: true)
        ..setConsent(analytics: true, marketingOptOut: true);
      await h.sdk.flush();
      final consents = [
        for (final call in h.calls)
          for (final item in call.batch) (item as Map)['consent'],
      ];
      expect(consents, [
        {'analytics': 'GRANTED'},
        {'analytics': 'GRANTED', 'marketing': 'DENIED'},
      ]);
      h.sdk.dispose();
    },
  );

  test(
    'denying drops the queue, forgets stored identity and ignores later events',
    () async {
      final storage = RecordingStorage({'msgmcp:consent': 'granted'});
      final h = harness(storage: storage, flushAt: 100);
      h.sdk
        ..track('signup')
        ..setConsent(analytics: false)
        ..track('signup')
        ..identify('user-1', token: 'x');
      await h.sdk.flush();
      await h.scheduler.advance(6000);
      expect(h.calls, isEmpty);
      expect(h.sdk.queued, 0);
      expect(h.sdk.consent, MsgmcpConsent.denied);
      expect(storage.values, {'msgmcp:consent': 'denied'});
      h.sdk.dispose();
    },
  );

  test(
    'restores the persisted queue, anonymous id and consent on the next launch',
    () async {
      final storage = RecordingStorage();
      final first = harness(storage: storage, answers: [503]);
      first.sdk
        ..setConsent(analytics: true)
        ..track('cart.add');
      await first.sdk.flush();
      first.sdk.dispose();
      final h = harness(storage: storage, uuid: () => 'not-a-uuid');
      await h.sdk.ready;
      expect(h.sdk.consent, MsgmcpConsent.granted);
      expect(h.sdk.anonymousId, first.sdk.anonymousId);
      expect(h.sdk.queued, 2);
      await h.sdk.flush();
      expect(
        [for (final item in h.calls.first.batch) (item as Map)['type']],
        ['identify', 'track'],
      );
      h.sdk.dispose();
    },
  );

  test('remembers a denial and ignores a corrupt stored queue', () async {
    final denied = harness(
      storage: RecordingStorage({'msgmcp:consent': 'denied'}),
    );
    await denied.sdk.ready;
    expect(denied.sdk.consent, MsgmcpConsent.denied);
    denied.sdk.dispose();
    final h = harness(
      storage: RecordingStorage({
        'msgmcp:consent': 'granted',
        'msgmcp:q': '{oops',
        'msgmcp:aid': 'tampered',
      }),
    );
    await h.sdk.ready;
    expect(h.sdk.queued, 0);
    expect(h.sdk.anonymousId, '00000000-0000-4000-8000-000000000001');
    h.sdk.dispose();
  });

  test('reports storage failures and keeps working in memory', () async {
    final h = harness(storage: _FailingStorage());
    h.sdk
      ..setConsent(analytics: true)
      ..track('signup');
    await h.sdk.flush();
    expect([for (final call in h.calls) ...call.batch], hasLength(2));
    expect(h.codes, contains('storage_failure'));
    h.sdk.dispose();
  });

  test('persists queue entries as JSON the next launch can read', () async {
    final storage = RecordingStorage({'msgmcp:consent': 'granted'});
    final h = harness(storage: storage, answers: [503], flushAt: 100);
    h.sdk.track('signup');
    await h.sdk.flush();
    final stored = jsonDecode(storage.values['msgmcp:q']!) as List<dynamic>;
    expect(((stored.single as Map)['item'] as Map)['event'], 'signup');
    h.sdk.dispose();
  });
}

class _FailingStorage implements MsgmcpStorage {
  @override
  Future<String?> read(String key) => Future.error(StateError('locked'));

  @override
  Future<void> write(String key, String value) =>
      Future.error(StateError('full'));

  @override
  Future<void> delete(String key) async {}
}
