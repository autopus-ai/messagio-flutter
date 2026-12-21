import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import 'config.dart';
import 'context.dart';
import 'delivery.dart';
import 'plan.dart';
import 'product_session.dart';
import 'queue.dart';
import 'rules/identity_token.dart';
import 'rules/json_writer.dart';
import 'rules/timestamp.dart';
import 'rules/validator.dart';
import 'storage.dart';

part 'client_ops.dart';

enum _Trigger { manual, interval, threshold, retry }

/// msgmcp CRM event client for Flutter apps (publishable key, `POST /v1/client/batch`).
///
/// Calls return at once and are applied one at a time in call order, because the persisted
/// state loads asynchronously and a consent decision must never race the events around it.
/// Until [setConsent] is called events stay in memory only; nothing is persisted or sent.
class MsgmcpCdp with WidgetsBindingObserver {
  /// Creates the client. With [flushOnBackground] it registers with the widgets binding
  /// (initialising it if needed) and flushes when the app is paused.
  MsgmcpCdp(this.config, {bool flushOnBackground = true})
      : _http = config.httpClient ?? http.Client(),
        _ownsHttp = config.httpClient == null,
        _url = config.endpoint.replace(
          path:
              '${config.endpoint.path.replaceAll(RegExp(r'/+$'), '')}/v1/client/batch',
          queryParameters: {'k': config.publishableKey},
        ) {
    _store = Persister(
      config.storage ?? SharedPreferencesStorage(),
      (detail) => _report(MsgmcpDiagnostic('storage_failure', detail: detail)),
    );
    _queue = EventQueue(
      _store,
      config.maxQueueItems,
      (dropped) => _report(MsgmcpDiagnostic('queue_overflow', detail: dropped)),
    );
    _context = buildContext(config);
    anonymousId = _newId();
    ready = _restore();
    _chain = ready.catchError((Object _) {});
    if (flushOnBackground) {
      _binding = WidgetsFlutterBinding.ensureInitialized()..addObserver(this);
      if (config.productAnalytics &&
          _binding?.lifecycleState == AppLifecycleState.resumed) {
        appOpened();
      }
    }
  }

  final MsgmcpConfig config;
  final http.Client _http;
  final bool _ownsHttp;
  final Uri _url;
  late final Persister _store;
  late final EventQueue _queue;
  late final Map<String, Object?> _context;
  final DeliveryState _state = DeliveryState();
  final Set<String> _warned = {};
  WidgetsBinding? _binding;
  void Function()? _cancelInterval;
  bool _disposed = false;
  int _pendingClears = 0;
  ProductSession _product = ProductSession();
  String? _token;
  late Future<void> _chain;

  /// Completes once the stored consent, identity and queue have been loaded.
  late final Future<void> ready;
  MsgmcpConsent consent = MsgmcpConsent.pending;
  late String anonymousId;

  int get queued => _queue.length;

  /// Records an event. Names follow ^[a-z][a-z0-9_.:]{0,63}$ with no run of six digits; an
  /// invalid event is dropped locally and reported as item_invalid.
  void track(String event, {Map<String, Object?>? properties}) =>
      _fire(() => _track(event, properties));

  void appOpened() => _productEvent(ProductEvent.opened);
  void appBackgrounded() => _productEvent(ProductEvent.backgrounded);
  void screenViewed(String screenKey) =>
      _productEvent(ProductEvent.screen, screenKey);
  void elementClicked(String elementKey) =>
      _productEvent(ProductEvent.click, elementKey);

  // Consent, logout and product signals share the same serialized command
  // chain. A signal without a prior grant must not be replayed after one.
  void _productEvent(ProductEvent event, [String? key]) {
    if (!config.productAnalytics || _disposed) return;
    final now = config.now();
    _fire(() async {
      if (consent != MsgmcpConsent.granted || _disposed) return;
      await _product.record(event, key, now, _track);
    });
  }

  /// Links this device to [userId]. [token] must be an identity token your backend signed
  /// for that user (sub == userId); user_id is attached only while it has > 30 s left.
  void identify(
    String userId, {
    required String token,
    Map<String, Object?>? traits,
  }) =>
      _fire(() => _identify(userId, token, traits));

  /// Grants or denies analytics consent. Granting persists the queue and starts sending;
  /// denying clears the queue and stops tracking. [marketingOptOut] sends marketing DENIED
  /// (a publishable key can never grant marketing consent).
  void setConsent({required bool analytics, bool marketingOptOut = false}) {
    if (analytics) {
      _fire(() => _grant(marketingOptOut));
    } else {
      _discard(_deny);
    }
  }

  // Stop the current delivery loop now. Each pending reset or withdrawal
  // holds its own barrier until its queued clear and storage writes finish.
  void _discard(void Function() clear) {
    _pendingClears++;
    _fire(() async {
      _product = ProductSession();
      clear();
      await _store.settled();
      _pendingClears--;
    });
  }

  /// Starts a fresh anonymous identity on logout: new anonymous id, token forgotten, queue
  /// cleared. Consent is kept because it is the device owner's choice.
  void reset() => _discard(() {
        anonymousId = _newId();
        if (consent == MsgmcpConsent.granted) {
          _store.write(StorageKeys.anonymousId, anonymousId);
        }
        _token = null;
        _store.delete(StorageKeys.token);
        _queue.clear();
        _clearRetry();
        _state
          ..attempt = 0
          ..backoffUntil = 0;
      });

  /// Sends everything queued so far and completes once the attempt and the storage writes
  /// it caused have finished. An explicit flush ignores an active backoff window.
  Future<void> flush() => _run(() => _flush(_Trigger.manual));

  /// Stops timers and the lifecycle observer. Queued events stay persisted if consented.
  void dispose() {
    _disposed = true;
    _cancelInterval?.call();
    _cancelInterval = null;
    _clearRetry();
    _binding?.removeObserver(this);
    if (_ownsHttp) _http.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) appOpened();
    if (state == AppLifecycleState.paused) {
      appBackgrounded();
      unawaited(flush());
    }
  }

  Future<T> _run<T>(FutureOr<T> Function() operation) {
    final next = _chain.then((_) => operation());
    _chain = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  void _fire(FutureOr<void> Function() operation) => unawaited(_run(operation));

  void _report(MsgmcpDiagnostic diagnostic) {
    try {
      config.onDiagnostic?.call(diagnostic);
    } catch (_) {
      // A throwing diagnostics callback must not break event delivery.
    }
  }
}
