import 'json_writer.dart';
import 'timestamp.dart';

// Client-side mirror of contracts/v1/crm-ingest.schema.json item rules, ported from
// scripts/crm-vectors-reference.mjs. Dart's RegExp follows ECMAScript semantics (no
// newline before `$`), so the patterns are the reference's own.
final _event = RegExp(r'^[a-z][a-z0-9_.:]{0,63}$');
final _sixDigits = RegExp(r'\d{6}');
final _eventId = RegExp(r'^[!-~]{1,128}$');
final anonymousIdPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
final _user = RegExp(r'^[^\u0000-\u001f\u007f]{1,128}$', unicode: true);
final _time = RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,3})?Z$');
final _propertyKey = RegExp(r'^[A-Za-z0-9_.:-]{1,64}$');
final _traitKey = RegExp(r'^[a-z][a-z0-9_]{0,39}$');
final _pii = RegExp(
  r'(^|[_.:-])(phone|mobile|tel|email|mail|rrn|jumin|ssn|card|password|passwd)([_.:-]|$)',
  caseSensitive: false,
);
const _reserved = {'email', 'name', 'external_id'};
const _itemKeys = {
  'track': {
    'type',
    'event_id',
    'event',
    'anonymous_id',
    'user_id',
    'timestamp',
    'properties',
    'context',
  },
  'identify': {
    'type',
    'event_id',
    'anonymous_id',
    'user_id',
    'timestamp',
    'traits',
    'consent',
    'context',
  },
};
const _contextFields = {
  'library': {'name', 'version'},
  'app': {'id', 'version', 'build'},
  'os': {'name', 'version'},
};

bool isValidEventName(Object? name) =>
    name is String && _event.hasMatch(name) && !_sixDigits.hasMatch(name);

/// True when a key looks like personal data. The SDK warns and never blocks on it.
bool piiHint(String key) => _pii.hasMatch(key);

bool _short(Object? value, int max) =>
    value is String && value.runes.length <= max;

// Depth counts the properties object as 1 and each nested container as one more level.
bool _valueValid(Object? value, int depth) {
  if (value is String) return utf8Length(value) <= 1024;
  if (value is num) return value.isFinite;
  if (value is bool || value == null) return true;
  if (depth >= 2) return false;
  if (value is List) {
    return value.length <= 64 &&
        value.every((entry) => _valueValid(entry, depth + 1));
  }
  return value is Map && _objectValid(value, depth + 1);
}

bool _objectValid(Map<dynamic, dynamic> object, int depth) =>
    object.length <= 64 &&
    object.entries.every(
      (entry) =>
          entry.key is String &&
          _propertyKey.hasMatch(entry.key as String) &&
          _valueValid(entry.value, depth),
    );

String? _propertiesCode(Object? value) {
  if (value is! Map || !_objectValid(value, 1)) return 'properties_invalid';
  return jsonByteLength(value) > 8192 ? 'properties_too_large' : null;
}

/// A secret key's identify may carry traits.email (a non-empty string, or null to remove the
/// address) where the email channel runs; this SDK's publishable route keeps it reserved
/// (x-semantics.email_trait).
String? _traitsCode(Object? value, bool secret) {
  if (value is! Map) return 'traits_invalid';
  final valid = value.length <= 100 &&
      value.entries.every(
        (entry) =>
            entry.key is String &&
            _traitKey.hasMatch(entry.key as String) &&
            (entry.value == null ||
                entry.value is bool ||
                (entry.value is num && (entry.value as num).isFinite) ||
                _short(entry.value, 256)),
      );
  if (!valid) return 'traits_invalid';
  if (secret &&
      value['email'] != null &&
      (value['email'] is! String || value['email'] == '')) {
    return 'traits_invalid';
  }
  return value.keys.any(
    (key) => _reserved.contains(key) && !(secret && key == 'email'),
  )
      ? 'trait_reserved'
      : null;
}

String? _consentCode(Object? value) {
  final valid = value is Map &&
      value.isNotEmpty &&
      value.entries.every(
        (entry) =>
            (entry.key == 'analytics' || entry.key == 'marketing') &&
            (entry.value == 'GRANTED' || entry.value == 'DENIED'),
      );
  return valid ? null : 'consent_invalid';
}

String? _contextCode(Object? value) {
  if (value is! Map) return 'context_invalid';
  for (final entry in value.entries) {
    final fields = _contextFields[entry.key];
    final part = entry.value;
    final bool valid;
    if (entry.key == 'locale' || entry.key == 'timezone') {
      valid = _short(part, 64);
    } else {
      // The reference uses JavaScript truthiness, so an empty library name or version fails.
      valid = fields != null &&
          part is Map &&
          part.entries.every(
            (field) => fields.contains(field.key) && _short(field.value, 64),
          ) &&
          (entry.key != 'library' ||
              (_nonEmpty(part['name']) && _nonEmpty(part['version'])));
    }
    if (!valid) return 'context_invalid';
  }
  return jsonByteLength(value) > 1024 ? 'context_too_large' : null;
}

bool _nonEmpty(Object? value) => value is String && value.isNotEmpty;

/// Returns null for an acceptable item, otherwise the first rejection code in the contract's
/// x-rejection-precedence order. [client] is the publishable route.
String? validateItem(
  Object? item, {
  required bool client,
  required bool hasToken,
}) {
  final keys = item is Map ? _itemKeys[item['type']] : null;
  if (item is! Map ||
      keys == null ||
      item.keys.any((key) => !keys.contains(key))) {
    return 'item_invalid';
  }
  final eventId = item['event_id'];
  if (eventId is! String || !_eventId.hasMatch(eventId)) {
    return 'invalid_event_id';
  }
  final timestamp = item['timestamp'];
  if (timestamp is! String ||
      !_time.hasMatch(timestamp) ||
      parseTimestamp(timestamp) == null) {
    return 'invalid_timestamp';
  }
  final anonymousId = item['anonymous_id'];
  if (item.containsKey('anonymous_id') &&
      !(anonymousId is String && anonymousIdPattern.hasMatch(anonymousId))) {
    return 'invalid_anonymous_id';
  }
  final userId = item['user_id'];
  if (item.containsKey('user_id') &&
      !(userId is String && _user.hasMatch(userId))) {
    return 'invalid_user_id';
  }
  if (!item.containsKey('anonymous_id') && !item.containsKey('user_id')) {
    return 'identity_missing';
  }
  final code = item['type'] == 'track'
      ? (isValidEventName(item['event']) ? null : 'invalid_event_name') ??
          (item.containsKey('properties')
              ? _propertiesCode(item['properties'])
              : null)
      : (item.containsKey('traits')
              ? _traitsCode(item['traits'], !client)
              : null) ??
          (item.containsKey('consent') ? _consentCode(item['consent']) : null);
  if (code != null) return code;
  if (item.containsKey('context')) {
    final contextFailure = _contextCode(item['context']);
    if (contextFailure != null) return contextFailure;
  }
  if (client &&
      (item.containsKey('user_id') || item.containsKey('traits')) &&
      !hasToken) {
    return 'identity_token_required';
  }
  final consent = item['consent'];
  if (client && consent is Map && consent['marketing'] == 'GRANTED') {
    return 'consent_not_allowed';
  }
  return null;
}

/// Every key of [properties], nested ones included, for the PII hint.
Iterable<String> propertyKeys(Map<String, Object?>? properties) sync* {
  if (properties == null) return;
  for (final MapEntry(:key, :value) in properties.entries) {
    yield key;
    if (value is Map<String, Object?>) yield* propertyKeys(value);
    if (value is List) {
      for (final entry in value) {
        if (entry is Map<String, Object?>) yield* propertyKeys(entry);
      }
    }
  }
}
