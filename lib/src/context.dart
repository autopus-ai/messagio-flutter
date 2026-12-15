import 'dart:math';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import 'config.dart';

const sdkVersion = '0.1.0';

/// The server derives the stored source from context.library.name and knows only the
/// msgmcp-ios and msgmcp-android mobile names, so the SDK reports the platform it runs on
/// and marks itself in the version's semver build metadata instead.
String libraryName(String? platform) => switch (platform) {
      'ios' => 'msgmcp-ios',
      'android' => 'msgmcp-android',
      _ => 'msgmcp-flutter',
    };

String _runningPlatform() => switch (defaultTargetPlatform) {
      TargetPlatform.iOS => 'ios',
      TargetPlatform.android => 'android',
      final other => other.name,
    };

// Context strings are capped at 64 code points; a long build string is cut rather than
// getting every event rejected with context_invalid.
String? _clip(String? value) {
  if (value == null || value.isEmpty) return null;
  final runes = value.runes.toList();
  return runes.length <= 64 ? value : String.fromCharCodes(runes.take(64));
}

Map<String, Object?>? _group(Map<String, String?> fields) {
  final members = <String, Object?>{
    for (final entry in fields.entries)
      if (_clip(entry.value) != null) entry.key: _clip(entry.value),
  };
  return members.isEmpty ? null : members;
}

/// The item context. It carries no IP, user agent, device model or location: the server
/// would not store them and they widen the privacy surface.
Map<String, Object?> buildContext(MsgmcpConfig config) {
  final platform = config.platform ?? _runningPlatform();
  final osName = switch (platform) {
    'ios' => 'iOS',
    'android' => 'Android',
    _ => platform,
  };
  final app = _group({
    'id': config.appId,
    'version': config.appVersion,
    'build': config.appBuild,
  });
  final os = _group({'name': osName, 'version': config.osVersion});
  final locale = _clip(
    config.locale ?? PlatformDispatcher.instance.locale.toLanguageTag(),
  );
  final timezone = _clip(config.timezone);
  return {
    'library': {
      'name': libraryName(platform),
      'version': '$sdkVersion+flutter',
    },
    if (app != null) 'app': app,
    if (os != null) 'os': os,
    if (locale != null && locale != 'und') 'locale': locale,
    if (timezone != null) 'timezone': timezone,
  };
}

final _secure = _tryRandomSecure();

Random _tryRandomSecure() {
  try {
    return Random.secure();
  } on UnsupportedError {
    return Random();
  }
}

/// A lowercase UUIDv4, the only event id the client route accepts.
String uuidv4() {
  final bytes = List<int>.generate(16, (_) => _secure.nextInt(256));
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  final hex =
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
