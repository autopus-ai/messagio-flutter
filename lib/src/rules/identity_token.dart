import 'dart:convert';

/// What the SDK can tell about an identity token without the secret: its subject, its expiry
/// and whether it still has more than 30 s to live. The server does the real verification.
class TokenInfo {
  const TokenInfo(this.sendable, this.sub, this.exp);

  static const refused = TokenInfo(false, null, null);

  final bool sendable;
  final String? sub;
  final num? exp;
}

final _segment = RegExp(r'^[A-Za-z0-9_-]+$');
final _signature = RegExp(r'^[A-Za-z0-9_-]{43}$');

Map<String, dynamic>? _decode(String part) {
  if (!_segment.hasMatch(part)) return null;
  try {
    final value = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(part))),
    );
    return value is Map<String, dynamic> ? value : null;
  } on FormatException {
    return null;
  }
}

/// Number.isInteger semantics: 1790086400.0 counts, 1.5 does not.
bool _isInteger(Object? value) =>
    value is int ||
    (value is double && value.isFinite && value == value.truncateToDouble());

/// Port of inspectIdentityToken (alg HS256, a 43-character signature, a string sub and an
/// integral exp); [nowSeconds] is Unix seconds.
TokenInfo inspectIdentityToken(Object? token, num nowSeconds) {
  final parts = token is String ? token.split('.') : const <String>[];
  if (parts.length != 3) return TokenInfo.refused;
  final header = _decode(parts[0]);
  final claims = _decode(parts[1]);
  if (header == null ||
      claims == null ||
      header['alg'] != 'HS256' ||
      !_signature.hasMatch(parts[2])) {
    return TokenInfo.refused;
  }
  final sub = claims['sub'];
  final exp = claims['exp'];
  if (sub is! String || !_isInteger(exp)) return TokenInfo.refused;
  final expiry = exp as num;
  return TokenInfo(expiry > nowSeconds + 30, sub, expiry);
}
