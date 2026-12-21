import 'dart:convert';

import 'rules/json_writer.dart';
import 'storage.dart';

typedef Item = Map<String, Object?>;

/// One queued wire item. [retried] marks an item already stripped and re-queued after a 401
/// identity_token_invalid, so a second rejection drops it instead of looping.
class Entry {
  Entry(this.item, {this.retried = false});

  final Item item;
  final bool retried;

  String get id => item['event_id'] as String;

  Map<String, Object?> toJson() => {'item': item, if (retried) 'retried': true};
}

/// The in-memory queue is authoritative. It is mirrored to storage only after analytics
/// consent is granted, because a pending consent must leave no trace on the device.
class EventQueue {
  EventQueue(this._store, this._limit, this._overflow);

  final Persister _store;
  final int _limit;
  final void Function(int dropped) _overflow;
  List<Entry> entries = [];
  bool _persistent = false;

  int get length => entries.length;

  /// Loads what an earlier run persisted ahead of anything gathered in memory, then saves.
  /// The client runs commands one at a time, so nothing mutates the queue during the read.
  Future<void> enablePersistence({required bool restore}) async {
    if (_persistent) return;
    // Fresh consent must never replay an old disk mirror after denial.
    final stored = restore ? await _store.read(StorageKeys.queue) : null;
    _persistent = true;
    final restored = <Entry>[];
    try {
      final parsed = jsonDecode(stored ?? '[]');
      if (parsed is List) {
        for (final entry in parsed) {
          final item = entry is Map ? entry['item'] : null;
          if (item is Map<String, dynamic> && item['event_id'] is String) {
            restored.add(Entry(item, retried: entry['retried'] == true));
          }
        }
      }
    } on FormatException {
      // A corrupt mirror is dropped rather than blocking every later event.
    }
    entries = [...restored, ...entries];
    _trim();
    _save();
  }

  void disablePersistence() {
    _persistent = false;
    _store.delete(StorageKeys.queue);
  }

  void add(Entry entry) {
    entries.add(entry);
    _trim();
    _save();
  }

  void remove(Set<String> ids) {
    if (ids.isEmpty) return;
    entries = entries.where((entry) => !ids.contains(entry.id)).toList();
    _save();
  }

  void replace(List<Entry> updated) {
    final byId = {for (final entry in updated) entry.id: entry};
    entries = entries.map((entry) => byId[entry.id] ?? entry).toList();
    _save();
  }

  void clear() {
    entries = [];
    _save();
  }

  void _trim() {
    final excess = entries.length - _limit;
    if (excess > 0) {
      entries = entries.sublist(excess);
      _overflow(excess);
    }
  }

  void _save() {
    if (_persistent) {
      _store.write(
        StorageKeys.queue,
        jsonStringify(entries.map((entry) => entry.toJson()).toList()),
      );
    }
  }
}
