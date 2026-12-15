/// RFC 3339 UTC timestamps as Unix milliseconds. Parsing mirrors the reference's
/// `pattern + Date.parse` pair: V8 accepts day 29-31 in any month (rolling over) and
/// 24:00:00 exactly, and rejects any other out-of-range field.
int? parseTimestamp(String text) {
  final b = text.codeUnits;
  if (!(b.length == 20 || (b.length >= 22 && b.length <= 24)) ||
      b.last != 0x5A) {
    return null;
  }
  int? digits(int start, int count) {
    var value = 0;
    for (var i = start; i < start + count; i++) {
      final digit = b[i] - 0x30;
      if (digit < 0 || digit > 9) return null;
      value = value * 10 + digit;
    }
    return value;
  }

  const separators = {4: 0x2D, 7: 0x2D, 10: 0x54, 13: 0x3A, 16: 0x3A};
  for (final entry in separators.entries) {
    if (b[entry.key] != entry.value) return null;
  }
  final year = digits(0, 4), month = digits(5, 2), day = digits(8, 2);
  final hour = digits(11, 2), minute = digits(14, 2), second = digits(17, 2);
  if (year == null ||
      month == null ||
      day == null ||
      hour == null ||
      minute == null ||
      second == null) {
    return null;
  }
  var millis = 0;
  if (b.length > 20) {
    final fraction = b.length - 21;
    final value = digits(20, fraction);
    if (b[19] != 0x2E || value == null) return null;
    millis = value * const [100, 10, 1][fraction - 1];
  }
  if (month < 1 ||
      month > 12 ||
      day < 1 ||
      day > 31 ||
      minute > 59 ||
      second > 59) {
    return null;
  }
  if (!(hour < 24 ||
      (hour == 24 && minute == 0 && second == 0 && millis == 0))) {
    return null;
  }
  final days = _daysFromCivil(year, month, 1) + day - 1;
  return (days * 86400 + hour * 3600 + minute * 60 + second) * 1000 + millis;
}

/// Formats like JavaScript's toISOString: three fractional digits and a Z suffix.
String formatTimestamp(int millis) =>
    DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true).toIso8601String();

// Howard Hinnant's days_from_civil for the proleptic Gregorian calendar.
int _daysFromCivil(int year, int month, int day) {
  final y = month <= 2 ? year - 1 : year;
  final era = (y >= 0 ? y : y - 399) ~/ 400;
  final yoe = y - era * 400;
  final mp = (month + 9) % 12;
  final doy = (153 * mp + 2) ~/ 5 + day - 1;
  final doe = yoe * 365 + yoe ~/ 4 - yoe ~/ 100 + doy;
  return era * 146097 + doe - 719468;
}
