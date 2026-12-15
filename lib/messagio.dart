/// Messagio CRM event ingest for Flutter apps: publishable key, `POST /v1/client/batch`,
/// consent-gated persisted queue, identity tokens and background flush. Pure Dart.
library;

export 'src/client.dart' show MsgmcpCdp;
export 'src/config.dart'
    show
        MsgmcpConfig,
        MsgmcpConsent,
        MsgmcpDiagnostic,
        MsgmcpScheduler,
        TimerScheduler;
export 'src/context.dart' show sdkVersion;
export 'src/storage.dart'
    show MemoryStorage, MsgmcpStorage, SharedPreferencesStorage;
