import 'dart:async';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'storage.dart';

/// Analytics consent. Pending keeps events in memory only; granted persists and sends;
/// denied drops everything.
enum MsgmcpConsent { pending, granted, denied }

/// Local drops, PII warnings and delivery problems. [detail] carries the contract rejection
/// code, the HTTP status, a count or a delay, depending on [code]:
/// pii_hint, item_invalid, item_too_large, dropped_too_old, queue_overflow,
/// identity_token_not_sendable, identity_token_subject_mismatch, identity_token_rejected,
/// batch_dropped, item_rejected, server_dropped, retry_scheduled, storage_failure.
class MsgmcpDiagnostic {
  const MsgmcpDiagnostic(this.code, {this.eventId, this.detail});

  final String code;
  final String? eventId;
  final Object? detail;

  @override
  String toString() =>
      'MsgmcpDiagnostic($code${eventId == null ? '' : ', $eventId'}${detail == null ? '' : ', $detail'})';
}

/// One-shot delayed work, injectable so tests fire timers by hand.
abstract interface class MsgmcpScheduler {
  /// Runs [work] after [delay]; the returned function cancels it.
  void Function() schedule(Duration delay, void Function() work);
}

class TimerScheduler implements MsgmcpScheduler {
  const TimerScheduler();

  @override
  void Function() schedule(Duration delay, void Function() work) =>
      Timer(delay, work).cancel;
}

final _publishableKey = RegExp(r'^pk_[0-9a-f]{32}$');

class MsgmcpConfig {
  MsgmcpConfig({
    required this.publishableKey,
    required this.appId,
    Uri? endpoint,
    this.appVersion,
    this.appBuild,
    this.platform,
    this.osVersion,
    this.locale,
    this.timezone,
    this.flushInterval = const Duration(seconds: 5),
    this.productAnalytics = false,
    this.flushAt = 20,
    this.maxQueueItems = 500,
    this.requestTimeout = const Duration(seconds: 30),
    this.storage,
    this.onDiagnostic,
    this.httpClient,
    this.scheduler = const TimerScheduler(),
    int Function()? now,
    double Function()? random,
    this.uuid,
  })  : endpoint = endpoint ?? Uri.parse('https://api.messag.io'),
        now = now ?? (() => DateTime.now().millisecondsSinceEpoch),
        random = random ?? Random().nextDouble {
    if (!_publishableKey.hasMatch(publishableKey)) {
      throw ArgumentError.value(
        publishableKey,
        'publishableKey',
        'must be a publishable key (pk_<32 hex>)',
      );
    }
    if (appId.isEmpty) {
      throw ArgumentError.value(
        appId,
        'appId',
        'must be the bundle id or package name',
      );
    }
  }

  /// pk_<32 lowercase hex>. Not a secret: it can only write and is bound to allowed app ids.
  final String publishableKey;

  /// Sent as Msgmcp-App-Id and context.app.id: the iOS bundle id or Android package name,
  /// which must be listed in the key's allowed_app_ids.
  final String appId;
  final Uri endpoint;
  final String? appVersion;
  final String? appBuild;

  /// ios or android selects the library name the server maps to its ios/android source.
  /// Defaults to the running platform.
  final String? platform;
  final String? osVersion;

  /// Defaults to the platform locale.
  final String? locale;

  /// An IANA zone such as Asia/Seoul. Dart has no portable way to read it, so it is sent
  /// only when given (for example from the flutter_timezone package).
  final String? timezone;
  final Duration flushInterval;

  /// Opt in to consent-gated lifecycle, screen and interaction events.
  final bool productAnalytics;
  final int flushAt;
  final int maxQueueItems;
  final Duration requestTimeout;

  /// Defaults to [SharedPreferencesStorage].
  final MsgmcpStorage? storage;
  final void Function(MsgmcpDiagnostic diagnostic)? onDiagnostic;
  final http.Client? httpClient;
  final MsgmcpScheduler scheduler;
  final int Function() now;
  final double Function() random;
  final String Function()? uuid;
}
