part of 'client.dart';

// The command bodies behind MsgmcpCdp's public calls. They run one at a time on the client's
// command chain, so none of them races another.
extension _Ops on MsgmcpCdp {
  // Reads the stored consent and, only when it is granted, the identity and queue an earlier
  // run persisted. A pending or denied device keeps everything in memory.
  Future<void> _restore() async {
    final stored = await _store.read(StorageKeys.consent);
    if (stored == 'denied') consent = MsgmcpConsent.denied;
    if (stored != 'granted') return;
    consent = MsgmcpConsent.granted;
    final id = await _store.read(StorageKeys.anonymousId);
    if (id != null && anonymousIdPattern.hasMatch(id)) {
      anonymousId = id;
    } else {
      _store.write(StorageKeys.anonymousId, anonymousId);
    }
    _token = await _store.read(StorageKeys.token);
    await _queue.enablePersistence(restore: true);
    _startInterval();
  }

  Future<void> _grant(bool marketingOptOut) async {
    final wasGranted = consent == MsgmcpConsent.granted;
    consent = MsgmcpConsent.granted;
    _store
      ..write(StorageKeys.consent, 'granted')
      ..write(StorageKeys.anonymousId, anonymousId);
    if (_token != null) _store.write(StorageKeys.token, _token!);
    await _queue.enablePersistence(restore: false);
    _startInterval();
    // Tell the profile about the grant once, and about a marketing opt-out whenever asked.
    if (!wasGranted || marketingOptOut) {
      await _enqueue({
        'type': 'identify',
        'consent': {
          'analytics': 'GRANTED',
          if (marketingOptOut) 'marketing': 'DENIED',
        },
      });
    }
    await _flush(_Trigger.threshold);
  }

  void _deny() {
    consent = MsgmcpConsent.denied;
    _store
      ..write(StorageKeys.consent, 'denied')
      ..delete(StorageKeys.anonymousId)
      ..delete(StorageKeys.token);
    _queue
      ..clear()
      ..disablePersistence();
    _cancelInterval?.call();
    _cancelInterval = null;
    _clearRetry();
  }

  Future<void> _track(String event, Map<String, Object?>? properties) async {
    if (consent == MsgmcpConsent.denied) return;
    for (final key in [event, ...propertyKeys(properties)]) {
      if (piiHint(key) && _warned.add(key)) {
        _report(MsgmcpDiagnostic('pii_hint', detail: key));
      }
    }
    await _enqueue({
      'type': 'track',
      'event': event,
      if (properties != null) 'properties': properties,
    });
  }

  Future<void> _identify(
    String userId,
    String token,
    Map<String, Object?>? traits,
  ) async {
    if (consent == MsgmcpConsent.denied) return;
    final info = inspectIdentityToken(token, config.now() / 1000);
    if (!info.sendable) {
      return _report(const MsgmcpDiagnostic('identity_token_not_sendable'));
    }
    if (info.sub != userId) {
      return _report(const MsgmcpDiagnostic('identity_token_subject_mismatch'));
    }
    _token = token;
    if (consent == MsgmcpConsent.granted) {
      _store.write(StorageKeys.token, token);
    }
    await _enqueue({'type': 'identify', if (traits != null) 'traits': traits});
  }

  Identity? _identity() {
    final token = _token;
    final info = inspectIdentityToken(token, config.now() / 1000);
    return info.sendable && info.sub != null && token != null
        ? (token: token, sub: info.sub!)
        : null;
  }

  Future<void> _enqueue(Map<String, Object?> partial) async {
    final sub = _identity()?.sub;
    final item = <String, Object?>{
      ...partial,
      'event_id': _newId(),
      'anonymous_id': anonymousId,
      if (sub != null) 'user_id': sub,
      'timestamp': formatTimestamp(config.now()),
      'context': _context,
    };
    final code = validateItem(item, client: true, hasToken: sub != null);
    if (code != null) {
      return _report(
        MsgmcpDiagnostic(
          'item_invalid',
          eventId: item['event_id'] as String,
          detail: code,
        ),
      );
    }
    // A JSON round trip detaches the item from maps the app may keep mutating.
    _queue.add(Entry(jsonDecode(jsonStringify(item)) as Map<String, dynamic>));
    if (consent == MsgmcpConsent.granted && _queue.length >= config.flushAt) {
      await _flush(_Trigger.threshold);
    }
  }

  Future<void> _flush(_Trigger trigger) async {
    if (consent != MsgmcpConsent.granted) return;
    final waits = trigger == _Trigger.interval || trigger == _Trigger.threshold;
    if (waits && config.now() < _state.backoffUntil) return;
    _clearRetry();
    await deliver(
      Delivery(
        queue: _queue,
        state: _state,
        config: config,
        client: _http,
        url: _url,
        report: _report,
        identity: _identity,
        forgetToken: () {
          _token = null;
          _store.delete(StorageKeys.token);
        },
        retry: (delay) => config.scheduler.schedule(
          delay,
          () => _fire(() => _flush(_Trigger.retry)),
        ),
        active: () =>
            _pendingClears == 0 &&
            consent == MsgmcpConsent.granted &&
            !_disposed,
      ),
    );
    await _store.settled();
  }

  void _startInterval() {
    if (_cancelInterval != null || _disposed) return;
    _cancelInterval = config.scheduler.schedule(config.flushInterval, () {
      _cancelInterval = null;
      if (consent != MsgmcpConsent.granted || _disposed) return;
      _startInterval();
      _fire(() => _flush(_Trigger.interval));
    });
  }

  void _clearRetry() {
    _state.cancelRetry?.call();
    _state.cancelRetry = null;
  }

  // A lowercase UUIDv4; an injected generator that returns anything else falls back.
  String _newId() {
    final id = (config.uuid ?? uuidv4)().toLowerCase();
    return anonymousIdPattern.hasMatch(id) ? id : uuidv4();
  }
}
