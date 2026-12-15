import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

RecordingStorage granted() => RecordingStorage({'msgmcp:consent': 'granted'});

(int, Object?, Map<String, String>) answer(List<String> rejected) => (
      200,
      {
        'rejected': [
          for (var i = 0; i < rejected.length; i++)
            {'index': i, 'code': rejected[i]},
        ],
      },
      const <String, String>{},
    );

List<Object?> details(Harness h, String code) => [
      for (final d in h.diagnostics)
        if (d.code == code) d.detail,
    ];

void main() {
  group('flush triggers', () {
    test('flushes at 20 queued events and every five seconds', () async {
      final h = harness(storage: granted());
      await h.sdk.ready;
      for (var i = 0; i < 19; i++) {
        h.sdk.track('page.view');
      }
      await pump();
      expect(h.calls, isEmpty);
      h.sdk.track('page.view');
      await pump();
      expect(h.calls.single.batch, hasLength(20));
      h.sdk.track('page.view');
      await h.scheduler.advance(5000);
      expect(h.calls, hasLength(2));
      h.sdk.dispose();
    });

    test('splits a backlog into bodies of at most 100 items', () async {
      final h = harness(storage: granted(), flushAt: 1000);
      for (var i = 0; i < 250; i++) {
        h.sdk.track('page.view');
      }
      await h.sdk.flush();
      expect([for (final call in h.calls) call.batch.length], [100, 100, 50]);
      expect(h.sdk.queued, 0);
      h.sdk.dispose();
    });

    test('caps the queue by dropping the oldest events', () async {
      final storage = granted();
      final h = harness(
        storage: storage,
        answers: [503],
        flushAt: 1000,
        maxQueueItems: 3,
      );
      for (var i = 0; i < 5; i++) {
        h.sdk.track('page.view', properties: {'i': i});
      }
      await h.sdk.flush();
      expect(h.sdk.queued, 3);
      final stored = jsonDecode(storage.values['msgmcp:q']!) as List<dynamic>;
      expect(
        (((stored.first as Map)['item'] as Map)['properties'] as Map)['i'],
        2,
      );
      expect(details(h, 'queue_overflow'), [1, 1]);
      h.sdk.dispose();
    });
  });

  group('retry policy', () {
    test(
      'retries 5xx and network failures with growing jittered backoff',
      () async {
        final h = harness(
          storage: granted(),
          answers: [500, const SocketException('offline'), 200],
        );
        h.sdk.track('signup');
        await h.sdk.flush();
        expect(h.calls, hasLength(1));
        await h.scheduler.advance(500);
        expect(h.calls, hasLength(2));
        // Interval flushes wait out the backoff window; the retry timer ends it.
        await h.scheduler.advance(999);
        expect(h.calls, hasLength(2));
        await h.scheduler.advance(1);
        expect(h.calls, hasLength(3));
        expect(h.sdk.queued, 0);
        expect(details(h, 'retry_scheduled'), [
          {'attempt': 1, 'delayMs': 500},
          {'attempt': 2, 'delayMs': 1000},
        ]);
        h.sdk.dispose();
      },
    );

    test('honours Retry-After on 429', () async {
      final h = harness(
        storage: granted(),
        answers: [
          (
            429,
            {
              'error': {'code': 'rate_limited'},
            },
            {'retry-after': '7'},
          ),
          200,
        ],
      );
      h.sdk.track('signup');
      await h.sdk.flush();
      await h.scheduler.advance(6000);
      expect(h.calls, hasLength(1));
      await h.scheduler.advance(1000);
      expect(h.calls, hasLength(2));
      h.sdk.dispose();
    });

    test('treats profile_cap_reached and other statuses as final', () async {
      final h = harness(
        storage: granted(),
        flushAt: 100,
        answers: [
          (
            429,
            {
              'error': {'code': 'profile_cap_reached', 'message': 'x'},
            },
            const <String, String>{},
          ),
          (
            403,
            {
              'error': {'code': 'app_id_not_allowed'},
            },
            const <String, String>{},
          ),
          400,
        ],
      );
      for (var i = 0; i < 3; i++) {
        h.sdk.track('signup');
        await h.sdk.flush();
      }
      expect(h.calls, hasLength(3));
      expect(h.sdk.queued, 0);
      expect(details(h, 'batch_dropped'), [
        {'status': 429, 'code': 'profile_cap_reached', 'count': 1},
        {'status': 403, 'code': 'app_id_not_allowed', 'count': 1},
        {'status': 400, 'code': null, 'count': 1},
      ]);
      h.sdk.dispose();
    });
  });

  group('per-item outcomes', () {
    test(
      'reports quiet rejections once per code and others every time, never retrying',
      () async {
        const quiet = [
          'event_name_unregistered',
          'invalid_event_id',
          'dropped_consent',
          'too_old',
        ];
        final h = harness(
          storage: granted(),
          answers: [
            answer([...quiet, 'dropped_consent', 'event_id_conflict']),
            answer(['dropped_consent']),
          ],
        );
        for (var i = 0; i < 6; i++) {
          h.sdk.track('page.view');
        }
        await h.sdk.flush();
        h.sdk.track('page.view');
        await h.sdk.flush();
        await h.scheduler.advance(60000);
        expect(h.calls, hasLength(2));
        expect(h.sdk.queued, 0);
        expect(details(h, 'server_dropped'), quiet);
        final rejected =
            h.diagnostics.where((d) => d.code == 'item_rejected').toList();
        expect(rejected.single.detail, 'event_id_conflict');
        expect(
          rejected.single.eventId,
          (h.calls.first.batch[5] as Map)['event_id'],
        );
        h.sdk.dispose();
      },
    );

    test('drops queued events the server would reject as too old', () async {
      final h = harness();
      h.sdk.track('old');
      await h.sdk.flush();
      h.clock.now = now0 + 31 * 86400000;
      h.sdk
        ..track('new')
        ..setConsent(analytics: true);
      await h.sdk.flush();
      expect(
        [
          for (final item in h.calls.first.batch)
            (item as Map)['event'] ?? item['type'],
        ],
        ['new', 'identify'],
      );
      expect(h.codes, ['dropped_too_old']);
      h.sdk.dispose();
    });
  });
}
