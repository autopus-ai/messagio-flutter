import 'dart:convert';

/// Compact JSON that reproduces JavaScript's `JSON.stringify` byte for byte. Every byte limit
/// in the ingest contract is the UTF-8 length of compact JSON as the reference computes it,
/// and Dart's own encoder writes `1.0` where JavaScript writes `1`, so the SDK writes request
/// bodies with this instead.
String jsonStringify(Object? value) {
  final out = StringBuffer();
  _write(value, out);
  return out.toString();
}

/// UTF-8 bytes of [text]. Lone surrogates count as U+FFFD (3 bytes), as with TextEncoder.
int utf8Length(String text) => utf8.encode(text).length;

/// UTF-8 bytes of the compact JSON form of [value].
int jsonByteLength(Object? value) => utf8Length(jsonStringify(value));

void _write(Object? value, StringBuffer out) {
  if (value == null) {
    out.write('null');
  } else if (value is bool) {
    out.write(value ? 'true' : 'false');
  } else if (value is num) {
    out.write(formatNumber(value));
  } else if (value is String) {
    _writeString(value, out);
  } else if (value is List) {
    out.write('[');
    for (var i = 0; i < value.length; i++) {
      if (i > 0) out.write(',');
      _write(value[i], out);
    }
    out.write(']');
  } else if (value is Map) {
    out.write('{');
    var first = true;
    value.forEach((key, entry) {
      if (!first) out.write(',');
      first = false;
      _writeString(key.toString(), out);
      out.write(':');
      _write(entry, out);
    });
    out.write('}');
  } else {
    throw ArgumentError.value(value, 'value', 'not a JSON value');
  }
}

/// ECMAScript Number::toString for finite numbers: integral values below 1e21 print without
/// a fraction; everything else uses the shortest round-trip form, which Dart shares.
String formatNumber(num number) {
  if (number is int) return number.toString();
  final value = number.toDouble();
  if (!value.isFinite) return 'null';
  if (value == 0) return '0';
  if (value == value.truncateToDouble() && value.abs() < 1e21) {
    return value.toStringAsFixed(0);
  }
  return value.toString();
}

void _writeString(String text, StringBuffer out) {
  out.write('"');
  final units = text.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    switch (unit) {
      case 0x22:
        out.write(r'\"');
      case 0x5C:
        out.write(r'\\');
      case 0x08:
        out.write(r'\b');
      case 0x0C:
        out.write(r'\f');
      case 0x0A:
        out.write(r'\n');
      case 0x0D:
        out.write(r'\r');
      case 0x09:
        out.write(r'\t');
      default:
        final high = unit >= 0xD800 && unit <= 0xDBFF;
        final low = unit >= 0xDC00 && unit <= 0xDFFF;
        if (high &&
            i + 1 < units.length &&
            units[i + 1] >= 0xDC00 &&
            units[i + 1] <= 0xDFFF) {
          out.writeCharCode(unit);
          out.writeCharCode(units[++i]);
        } else if (unit < 0x20 || high || low) {
          // Well-formed JSON.stringify escapes control characters and lone surrogates.
          out.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
        } else {
          out.writeCharCode(unit);
        }
    }
  }
  out.write('"');
}
