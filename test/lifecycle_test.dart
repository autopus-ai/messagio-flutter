import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:messagio/messagio.dart';
import 'package:messagio/src/context.dart';
import 'package:messagio/src/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'flushes when the app is paused and stops observing after dispose',
    () async {
      final server = FakeServer([200]);
      final sdk = MsgmcpCdp(
        MsgmcpConfig(
          publishableKey: key,
          appId: appId,
          storage: RecordingStorage({'msgmcp:consent': 'granted'}),
          httpClient: server.client,
          platform: 'ios',
          flushAt: 100,
        ),
      );
      sdk.track('cart.add');
      await sdk.ready;
      final binding = TestWidgetsFlutterBinding.instance;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await pump();
      expect(server.calls, isEmpty);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pump();
      expect(server.calls, hasLength(1));
      final call = server.calls.single;
      expect(
        call.url.toString(),
        'https://api.messag.io/v1/client/batch?k=$key',
      );
      expect(
        (call.batch.single as Map)['context'],
        containsPair('library', {
          'name': 'msgmcp-ios',
          'version': '$sdkVersion+flutter',
        }),
      );
      sdk.dispose();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      sdk.track('after.dispose');
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pump();
      expect(server.calls, hasLength(1));
    },
  );

  test(
    'maps the platform to the library name the server knows and clips context strings',
    () async {
      expect(libraryName('ios'), 'msgmcp-ios');
      expect(libraryName('android'), 'msgmcp-android');
      expect(libraryName('linux'), 'msgmcp-flutter');
      final h = harness(platform: 'linux', appBuild: 'b' * 80);
      h.sdk.setConsent(analytics: true);
      await h.sdk.flush();
      final context = (h.calls.single.batch.single as Map)['context'] as Map;
      expect((context['library'] as Map)['name'], 'msgmcp-flutter');
      expect(context['os'], {'name': 'linux', 'version': '15'});
      expect(((context['app'] as Map)['build'] as String).length, 64);
      h.sdk.dispose();
    },
  );

  test('refuses a secret key or a missing app id', () {
    expect(
      () => MsgmcpConfig(
        publishableKey: 'msk_ev_0123456789abcdef0123456789abcdef.x',
        appId: appId,
      ),
      throwsArgumentError,
    );
    expect(
      () => MsgmcpConfig(publishableKey: key, appId: ''),
      throwsArgumentError,
    );
  });

  test(
    'drops invalid events with the contract code and reports personal-data keys once',
    () async {
      final h = harness();
      h.sdk
        ..track('Signup')
        ..track('otp_01012345678')
        ..track('signup', properties: {'bad key': 1})
        ..track(
          'signup',
          properties: {
            'user_phone': 'x',
            'nested': {'email': 'y'},
            'list': [1, 2],
          },
        )
        ..track('signup', properties: {'user_phone': 'y'});
      await h.sdk.flush();
      expect(
        [for (final d in h.diagnostics) (d.code, d.detail)],
        [
          ('item_invalid', 'invalid_event_name'),
          ('item_invalid', 'invalid_event_name'),
          ('item_invalid', 'properties_invalid'),
          ('pii_hint', 'user_phone'),
          ('pii_hint', 'email'),
        ],
      );
      expect(h.sdk.queued, 2);
      h.sdk.dispose();
    },
  );

  test(
    'survives a diagnostics callback that throws and an id generator that is not UUIDv4',
    () async {
      final h = harness(
        onDiagnostic: (_) => throw StateError('boom'),
        uuid: () => '1',
      );
      h.sdk
        ..track('Bad')
        ..track('good');
      await h.sdk.flush();
      expect(h.sdk.queued, 1);
      expect(
        h.sdk.anonymousId,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(uuidv4(), isNot(uuidv4()));
      h.sdk.dispose();
    },
  );

  test(
    'the shared_preferences adapter round-trips and the persister coalesces writes',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = SharedPreferencesStorage();
      await storage.write('a', '1');
      expect(await storage.read('a'), '1');
      await storage.delete('a');
      expect(await storage.read('a'), isNull);
      final recording = RecordingStorage();
      final persister = Persister(recording, (_) {})
        ..write('a', '1')
        ..write('b', '1')
        ..write('b', '2');
      expect(await persister.read('b'), '2');
      await persister.settled();
      expect(recording.writes, ['a', 'b']);
      expect(recording.values, {'a': '1', 'b': '2'});
    },
  );

  test('the default timer scheduler runs and cancels work', () async {
    var runs = 0;
    const scheduler = TimerScheduler();
    scheduler.schedule(Duration.zero, () => runs++);
    scheduler.schedule(Duration.zero, () => runs += 10)();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(runs, 1);
  });
}
