import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:messagio/messagio.dart';

import 'helpers.dart';

List<Map<String, dynamic>> events(Harness h) => h.calls
    .expand((call) => call.batch)
    .cast<Map<String, dynamic>>()
    .where((item) => item['type'] == 'track')
    .toList();

List<String> names(Harness h) =>
    events(h).map((item) => item['event'] as String).toList();

void main() {
  test('restored consent captures an already resumed app only once', () async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final server = FakeServer([200]);
    final sdk = MsgmcpCdp(
      MsgmcpConfig(
        publishableKey: key,
        appId: appId,
        productAnalytics: true,
        storage: RecordingStorage({'msgmcp:consent': 'granted'}),
        httpClient: server.client,
      ),
    );
    addTearDown(sdk.dispose);
    sdk.appOpened();
    await sdk.flush();
    expect(
      server.calls.single.batch.map((item) => item['event']),
      ['session.started', 'app.opened'],
    );
  });

  test('opt-in only; pending product activity is never replayed', () async {
    for (final enabled in [false, true]) {
      final h = harness(productAnalytics: enabled);
      h.sdk
        ..appOpened()
        ..screenViewed('early')
        ..elementClicked('before')
        ..setConsent(analytics: true)
        ..track('manual')
        ..appBackgrounded()
        ..screenViewed('home');
      await h.sdk.flush();
      expect(
        names(h),
        enabled ? ['manual', 'session.started', 'screen.viewed'] : ['manual'],
      );
      h.sdk.dispose();
    }
  });

  test('lifecycle edges, screens and clicks share the existing queue',
      () async {
    final h = harness(
      productAnalytics: true,
      storage: RecordingStorage({'msgmcp:consent': 'granted'}),
    );
    h.sdk
      ..didChangeAppLifecycleState(AppLifecycleState.resumed)
      ..appOpened()
      ..screenViewed('checkout-step_1')
      ..screenViewed('checkout-step_1')
      ..elementClicked('checkout.pay')
      ..didChangeAppLifecycleState(AppLifecycleState.inactive)
      ..didChangeAppLifecycleState(AppLifecycleState.resumed)
      ..didChangeAppLifecycleState(AppLifecycleState.paused);
    await pump();
    expect(h.calls, hasLength(1));
    expect(names(h), [
      'session.started',
      'app.opened',
      'screen.viewed',
      'element.clicked',
      'app.backgrounded',
    ]);
    expect(events(h)[2]['properties'], {'screen_key': 'checkout-step_1'});
    expect(events(h)[3]['properties'], {'element_key': 'checkout.pay'});
    h.sdk
      ..appBackgrounded()
      ..didChangeAppLifecycleState(AppLifecycleState.resumed)
      ..screenViewed('checkout-step_1')
      ..screenViewed('home')
      ..screenViewed('checkout-step_1');
    await h.sdk.flush();
    expect(names(h).skip(5), [
      'app.opened',
      'screen.viewed',
      'screen.viewed',
      'screen.viewed',
    ]);
    h.sdk
      ..dispose()
      ..elementClicked('late');
    await pump();
    expect(h.sdk.queued, 0);
  });

  test('invalid keys cannot create a session or leak into events', () async {
    final h = harness(productAnalytics: true);
    h.sdk.setConsent(analytics: true);
    for (final key in [
      '',
      '123',
      'user123456',
      'name@example.com',
      '/order?id=9',
      'raw text',
      'x\n',
      'a' * 65,
    ]) {
      h.sdk
        ..screenViewed(key)
        ..elementClicked(key);
    }
    h.sdk
      ..elementClicked('cta')
      ..elementClicked('cta');
    await h.sdk.flush();
    expect(names(h), ['session.started', 'element.clicked', 'element.clicked']);
    expect(events(h)[1]['properties'], {'element_key': 'cta'});
    expect(h.diagnostics.toString(), isNot(contains('name@example.com')));
    h.sdk.dispose();
  });

  test('session boundary, logout and consent revocation', () async {
    final h = harness(productAnalytics: true);
    h.sdk
      ..setConsent(analytics: true)
      ..screenViewed('home');
    await h.sdk.flush();
    h.clock.now += 1799999;
    h.sdk.elementClicked('buy');
    await h.sdk.flush();
    h.clock.now += 1800000;
    h.sdk.screenViewed('home');
    await h.sdk.flush();
    expect(names(h), [
      'session.started',
      'screen.viewed',
      'element.clicked',
      'session.started',
      'screen.viewed',
    ]);
    h.sdk
      ..reset()
      ..screenViewed('home');
    await h.sdk.flush();
    expect(names(h).skip(5), ['session.started', 'screen.viewed']);
    h.sdk
      ..elementClicked('queued')
      ..setConsent(analytics: false)
      ..elementClicked('denied')
      ..setConsent(analytics: true)
      ..screenViewed('home');
    await h.sdk.flush();
    expect(names(h).skip(7), ['session.started', 'screen.viewed']);
    h.clock.now -= 1;
    h.sdk
      ..elementClicked('start')
      ..screenViewed('home');
    await h.sdk.flush();
    expect(names(h).skip(9), [
      'session.started',
      'element.clicked',
      'screen.viewed',
    ]);
    h.sdk.dispose();
  });
}
