import 'config.dart';
import 'queue.dart';
import 'rules/batching.dart';
import 'rules/json_writer.dart';
import 'rules/timestamp.dart';
import 'rules/validator.dart';

const clientMaxItems = 100;
const clientMaxBytes = 65536;

/// A sendable identity token and its subject.
typedef Identity = ({String token, String sub});

/// One request's worth of work, decided from the queue right before sending.
class Plan {
  Plan(this.drop, this.entries, this.body);

  final Set<String> drop;
  final List<Entry> entries;
  final String body;
}

Item stripIdentity(Item item) => Map.of(item)
  ..remove('user_id')
  ..remove('traits');

/// Drops what the server could only reject (too old, invalid, oversize), strips identity the
/// current token cannot vouch for, and cuts the first contract-sized batch.
Plan makePlan(
  List<Entry> queued,
  Identity? identity,
  int now,
  void Function(MsgmcpDiagnostic) report,
) {
  final drop = <String>{};
  final candidates = <(Entry, Item)>[];
  for (final entry in queued) {
    var item = Map.of(entry.item);
    final userId = item['user_id'];
    if (userId is String && userId != identity?.sub) {
      item = stripIdentity(item);
    } else if (!item.containsKey('user_id')) {
      item.remove('traits');
    }
    // An identify left with nothing to say after stripping is not worth a request.
    if (item['type'] == 'identify' &&
        !item.containsKey('traits') &&
        !item.containsKey('consent') &&
        !item.containsKey('user_id')) {
      drop.add(entry.id);
      continue;
    }
    final timestamp = item['timestamp'];
    if (isStale(now, timestamp is String ? parseTimestamp(timestamp) : null)) {
      drop.add(entry.id);
      report(MsgmcpDiagnostic('dropped_too_old', eventId: entry.id));
      continue;
    }
    final code = validateItem(item, client: true, hasToken: identity != null);
    if (code != null) {
      drop.add(entry.id);
      report(MsgmcpDiagnostic('item_invalid', eventId: entry.id, detail: code));
      continue;
    }
    candidates.add((entry, item));
  }
  final needsToken = identity != null &&
      candidates.any((candidate) => candidate.$2.containsKey('user_id'));
  final envelope = <String, Object?>{
    'batch': const <Object?>[],
    'sent_at': formatTimestamp(now),
    if (needsToken) 'identity_token': identity.token,
  };
  final sizes = [
    for (final candidate in candidates) jsonByteLength(candidate.$2),
  ];
  final split = splitBatch(
    sizes,
    clientMaxItems,
    clientMaxBytes,
    jsonByteLength(envelope),
  );
  for (final index in split.oversize) {
    drop.add(candidates[index].$1.id);
    report(
      MsgmcpDiagnostic('item_too_large', eventId: candidates[index].$1.id),
    );
  }
  final first = [
    for (final index
        in split.chunks.isEmpty ? const <int>[] : split.chunks.first)
      candidates[index],
  ];
  final body = jsonStringify({
    ...envelope,
    'batch': [for (final candidate in first) candidate.$2],
  });
  return Plan(drop, [for (final candidate in first) candidate.$1], body);
}
