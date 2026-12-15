import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Runs the delivery-outcome and reset vectors against the whole client, so the answer
/// parsing, the retry rule and the persisted queue are covered together.
void main() {
  group('shared delivery-outcome vectors', () {
    for (final c in vectors('delivery-outcome')['cases'] as List<dynamic>) {
      final name = c['name'] as String;
      test(name, () async {
        final retryAfter = c['retry_after'] as String?;
        final Answer answer = c['network_error'] == true
            ? const SocketException('offline')
            : (
                c['status'] as int,
                c['body'],
                retryAfter == null
                    ? const <String, String>{}
                    : {'retry-after': retryAfter},
              );
        final h = harness(
          answers: [answer, 200],
          storage: RecordingStorage({'msgmcp:consent': 'granted'}),
          flushAt: 100,
        );
        await h.sdk.ready;
        h.sdk.track('signup');
        await h.sdk.flush();
        final outcome = c['outcome'] as String;
        expect(h.calls, hasLength(1));
        expect(h.sdk.queued, outcome == 'retry' ? 1 : 0, reason: 'queued');
        expect(
          h.codes.contains('batch_dropped'),
          outcome == 'drop',
          reason: 'dropped',
        );
        expect(
          h.codes.contains('retry_scheduled'),
          outcome == 'retry',
          reason: 'retry',
        );
        // A retry waits for its backoff; a final answer leaves nothing to send again.
        await h.scheduler.advance(60000);
        expect(h.calls, hasLength(outcome == 'retry' ? 2 : 1));
        h.sdk.dispose();
      });
    }
  });

  group('shared reset vectors', () {
    for (final c in vectors('reset')['cases'] as List<dynamic>) {
      final name = c['name'] as String;
      final expected = c['expected'] as Map<String, dynamic>;
      test(name, () async {
        final storage = RecordingStorage(
          c['consent'] == 'granted' ? {'msgmcp:consent': 'granted'} : {},
        );
        final h = harness(answers: [503], storage: storage, flushAt: 1000);
        await h.sdk.ready;
        if (c['identified'] == true) {
          h.sdk.identify('user-1', token: token('user-1', nowSeconds + 3600));
        }
        for (var i = 0; i < (c['queued_before'] as int); i++) {
          h.sdk.track('page.view');
        }
        await pump();
        final before = h.sdk.anonymousId;
        h.sdk.reset();
        for (var i = 0; i < (c['track_after_reset'] as int); i++) {
          h.sdk.track('page.view');
        }
        await pump();
        expect(h.sdk.queued, expected['queued_after_reset']);
        expect(
          h.sdk.anonymousId != before,
          expected['anonymous_id_rotated'],
        );
        expect(
          storage.values.containsKey('msgmcp:tok'),
          expected['identity_token_kept'],
        );
        expect(h.sdk.consent.name, expected['consent_after_reset']);
        h.sdk.dispose();
        final restarted = harness(answers: [503], storage: storage);
        await restarted.sdk.ready;
        expect(restarted.sdk.queued, expected['queued_after_restart']);
        restarted.sdk.dispose();
      });
    }
  });
}
