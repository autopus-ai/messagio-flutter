import 'dart:math' as math;

const _minute = 60000;
const _day = 1440 * _minute;

/// The server's answer for one item timestamp under its clock-skew rule.
class ClockResult {
  const ClockResult(this.outcome, this.at, this.adjusted);

  /// accepted, too_old or clamped.
  final String outcome;
  final int? at;
  final bool adjusted;
}

/// Port of adjustClock: the server's skew correction and time window. The SDK runs it with
/// sent_at = received_at to drop queued items the server could only reject as too_old.
ClockResult adjustClock(int received, int? sent, int occurred) {
  var adjusted = false;
  var at = occurred;
  if (sent != null && (received - sent).abs() > _minute) {
    at += received - sent;
    adjusted = true;
  }
  if (at < received - 30 * _day) return ClockResult('too_old', null, adjusted);
  if (at > received + 10 * _minute) {
    return ClockResult('clamped', received, true);
  }
  return ClockResult('accepted', at, adjusted);
}

/// Per-item answers a retry cannot change: the name needs registering with a secret key or
/// in the console, the id or timestamp is out of contract, or the profile denied analytics
/// (dropped_consent is the person's choice, not a failure).
const quietCodes = {
  'event_name_unregistered',
  'invalid_event_id',
  'dropped_consent',
  'too_old',
};

/// The local drop rule: the raw 34-day bound the server applies whatever sent_at says, then
/// the corrected 30-day window. The SDK stamps sent_at from the same clock as the item, so
/// the corrected check is the device-clock age. An unreadable timestamp is stale too.
bool isStale(int now, int? occurred) {
  if (occurred == null || occurred < now - 34 * _day) return true;
  return adjustClock(now, now, occurred).outcome == 'too_old';
}

/// The result of [splitBatch]: chunks of item indexes and the indexes too large to send.
class SplitResult {
  const SplitResult(this.chunks, this.oversize);
  final List<List<int>> chunks;
  final List<int> oversize;
}

/// Port of splitBatch: greedy in-order cutting where a body costs overhead + sizes + one
/// comma per additional item. An item that cannot fit alone is reported in oversize.
SplitResult splitBatch(
  List<int> sizes,
  int maxItems,
  int maxBytes,
  int overhead,
) {
  final chunks = <List<int>>[];
  final oversize = <int>[];
  var current = <int>[];
  var used = overhead;
  for (var index = 0; index < sizes.length; index++) {
    final size = sizes[index];
    if (overhead + size > maxBytes) {
      oversize.add(index);
      continue;
    }
    if (current.length == maxItems ||
        used + size + (current.isEmpty ? 0 : 1) > maxBytes) {
      chunks.add(current);
      current = <int>[];
      used = overhead;
    }
    used += size + (current.isEmpty ? 0 : 1);
    current.add(index);
  }
  if (current.isNotEmpty) chunks.add(current);
  return SplitResult(chunks, oversize);
}

/// Equal-jitter exponential backoff from 1 s to 60 s; a Retry-After raises the floor but
/// never past 60 s. [random] is in [0, 1).
double backoffDelay(int attempt, double random, [double retryAfterMs = 0]) {
  final ceiling = math.min(
    60000.0,
    1000.0 * math.pow(2, math.min(attempt, 16)),
  );
  return math.min(
    60000.0,
    math.max(retryAfterMs, ceiling / 2 + random * ceiling / 2),
  );
}
