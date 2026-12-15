import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

/// Small string values the SDK keeps across launches: the anonymous id, the consent choice,
/// the identity token and the event queue. Implement it to use another store, for example
/// flutter_secure_storage for the token.
abstract interface class MsgmcpStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Keeps values for the life of the process only.
class MemoryStorage implements MsgmcpStorage {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// The default store: app-private SharedPreferences (NSUserDefaults on iOS, an XML file in
/// the app sandbox on Android). Not encrypted; the token it holds is short-lived and can only
/// write events for one user through a write-only endpoint.
class SharedPreferencesStorage implements MsgmcpStorage {
  SharedPreferencesStorage([Future<SharedPreferences>? preferences])
      : _preferences = preferences ?? SharedPreferences.getInstance();

  final Future<SharedPreferences> _preferences;

  @override
  Future<String?> read(String key) async => (await _preferences).getString(key);

  @override
  Future<void> write(String key, String value) async =>
      (await _preferences).setString(key, value);

  @override
  Future<void> delete(String key) async => (await _preferences).remove(key);
}

/// Storage keys, shared with the browser and React Native SDKs.
abstract final class StorageKeys {
  static const anonymousId = 'msgmcp:aid';
  static const queue = 'msgmcp:q';
  static const consent = 'msgmcp:consent';
  static const token = 'msgmcp:tok';
}

/// Keeps the in-memory state authoritative and writes behind it. Writes to one key coalesce
/// to the latest value and run one at a time, so a burst of events costs one write per key
/// and an older value never lands last.
class Persister {
  Persister(this._storage, this._fail);

  final MsgmcpStorage _storage;
  final void Function(String detail) _fail;
  final Map<String, String?> _pending = {};
  Future<void>? _running;

  Future<String?> read(String key) async {
    if (_pending.containsKey(key)) return _pending[key];
    try {
      return await _storage.read(key);
    } catch (error) {
      _fail('read $key failed: $error');
      return null;
    }
  }

  void write(String key, String value) => _queue(key, value);

  void delete(String key) => _queue(key, null);

  /// Completes once every write requested so far has reached the storage.
  Future<void> settled() async {
    while (_running != null) {
      await _running;
    }
  }

  void _queue(String key, String? value) {
    _pending.remove(key);
    _pending[key] = value;
    _running ??= _drain();
  }

  Future<void> _drain() async {
    while (_pending.isNotEmpty) {
      final key = _pending.keys.first;
      final value = _pending.remove(key);
      try {
        await (value == null
            ? _storage.delete(key)
            : _storage.write(key, value));
      } catch (error) {
        _fail('write $key failed: $error');
      }
    }
    _running = null;
  }
}
