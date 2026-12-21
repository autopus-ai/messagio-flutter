import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:messagio/messagio.dart';

import 'helpers.dart';

void main() {
  test('fresh consent cannot revive a stale queue after denial', () async {
    final storage = RecordingStorage({'msgmcp:consent': 'granted'});
    final initial = harness(storage: storage, answers: [503]);
    initial.sdk.track('old.manual');
    await initial.sdk.flush();
    expect(storage.values['msgmcp:q'], contains('old.manual'));
    initial.sdk.dispose();
    storage.values['msgmcp:consent'] = 'denied';
    final h = harness(storage: storage);
    h.sdk
      ..setConsent(analytics: true)
      ..track('fresh');
    await h.sdk.flush();
    final tracks = h.calls.expand((call) => call.batch).where(
          (item) => item['type'] == 'track',
        );
    expect(tracks.map((item) => item['event']), ['fresh']);
    h.sdk.dispose();
  });

  for (final action in ['revoke', 'reset']) {
    test('stops in-flight and queued continuations across $action', () async {
      final first = Completer<void>();
      final release = Completer<void>();
      final batches = <List<String>>[];
      final client = MockClient((request) async {
        final batch = jsonDecode(request.body)['batch'] as List<dynamic>;
        batches.add([
          for (final item in batch)
            if (item['type'] == 'track') item['event'] as String,
        ]);
        if (batches.length == 1) {
          first.complete();
          await release.future;
        }
        return http.Response(
          jsonEncode(
              {'accepted': batch.length, 'duplicate': 0, 'rejected': []}),
          200,
        );
      });
      final sdk = MsgmcpCdp(
        MsgmcpConfig(
          publishableKey: key,
          appId: appId,
          productAnalytics: true,
          flushAt: 1000,
          storage: RecordingStorage({'msgmcp:consent': 'granted'}),
          httpClient: client,
        ),
        flushOnBackground: false,
      );
      addTearDown(sdk.dispose);
      for (var i = 0; i < 130; i++) {
        sdk.elementClicked('buy');
      }
      final flushing = sdk.flush();
      await first.future;
      sdk.track('old.manual');
      final queued = sdk.flush();
      if (action == 'reset') {
        sdk.reset();
      } else {
        sdk.setConsent(analytics: false);
      }
      sdk
        ..setConsent(analytics: true)
        ..screenViewed('fresh');
      release.complete();
      await Future.wait([flushing, queued, sdk.flush()]);
      expect(batches.first, hasLength(100));
      expect(batches.skip(1).expand((batch) => batch), [
        'session.started',
        'screen.viewed',
      ]);
      expect(sdk.queued, 0);
    });
  }
}
