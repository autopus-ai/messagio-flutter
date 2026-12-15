# messagio (Flutter)

[설치 안내 · Installation](../README.md)

메시지오 CRM 이벤트 수집(`POST /v1/client/batch`)을 위한 Flutter SDK입니다. 플랫폼 채널 없이
순수 Dart로 동작하며, 공개 키(`pk_…`)로 이벤트와 식별 정보만 보냅니다.
The Flutter SDK for Messagio CRM event ingest (`POST /v1/client/batch`). Pure Dart with no
platform channels; it sends events and identity with a publishable key only.

- 지원 환경 / Platforms: Flutter 3.22+ (Dart 3.4+); iOS and Android
- 의존성 / Dependencies: `http`, `shared_preferences`
- 연동 안내 / Integration guide: [Messagio developer guide](https://messag.io/developers)

> **상태 / Status:** 이 패키지는 계약과 공유
> 벡터에 맞춰 Docker 컨테이너(Flutter 3.44.0)에서 `dart analyze`와 `flutter test`만 통과했으며,
> 실제 기기와 실제 서버를 상대로는 검증하지 않았습니다.
>
> This package passes `dart analyze` and
> `flutter test` in a Flutter 3.44.0 container against the contract and the shared vectors only;
> it has not run on a device or against a real server.

---

## 한국어 빠른 시작

### 1. 설치

위 설치 안내에서 앱에 SDK를 추가하세요.

### 2. 초기화

```dart
import 'package:flutter/widgets.dart';
import 'package:messagio/messagio.dart';

late final MsgmcpCdp cdp;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  cdp = MsgmcpCdp(MsgmcpConfig(
    publishableKey: 'pk_0123456789abcdef0123456789abcdef',
    appId: 'com.example.shop', // 필수: iOS 번들 ID 또는 Android 패키지 이름
    appVersion: '1.4.0',
    onDiagnostic: (d) => debugPrint('msgmcp: $d'),
  ));
  runApp(const MyApp());
}
```

`appId`는 `Msgmcp-App-Id` 헤더와 `context.app.id`로 전송되며 키의 `allowed_app_ids`에 등록돼
있어야 합니다. 순수 Dart로는 번들 ID를 읽을 수 없으므로 직접 넣거나, 이미
[`package_info_plus`](https://pub.dev/packages/package_info_plus)를 쓰고 있다면
`(await PackageInfo.fromPlatform()).packageName`을 넘기세요(SDK는 이 패키지에 의존하지 않습니다).
클라이언트는 `WidgetsBindingObserver`로 등록되어 앱이 `paused`(백그라운드)로 바뀌면 큐를 보냅니다.
기본 저장소는 `SharedPreferences`이며, `storage:`에 `MsgmcpStorage` 구현을 넣어 바꿀 수 있습니다
(예: 토큰을 `flutter_secure_storage`에 보관).

### 3. 동의

```dart
cdp.setConsent(analytics: true);                         // 저장과 전송을 시작합니다
cdp.setConsent(analytics: true, marketingOptOut: true);  // 마케팅 수신 거부(DENIED)도 함께 보냅니다
cdp.setConsent(analytics: false);                        // 큐와 저장된 식별 정보를 지우고 수집을 멈춥니다
```

동의 전(pending)에는 이벤트·익명 ID·토큰을 메모리에만 두고 저장하거나 전송하지 않습니다. 공개
키로는 마케팅 동의 GRANTED를 보낼 수 없습니다.

### 4. 이벤트와 식별

```dart
cdp.track('product.view', properties: {'sku': 'A-100', 'price': 12000});
cdp.identify('user-42', token: tokenFromBackend, traits: {'plan': 'pro'});
cdp.reset(); // 로그아웃: 새 익명 ID, 토큰과 큐 삭제
```

이벤트 이름은 `^[a-z][a-z0-9_.:]{0,63}$`이고 숫자 6자리 이상 연속은 안 됩니다. 규칙에 맞지 않는
이벤트는 로컬에서 버리고 `item_invalid`로 알립니다. identity token은 반드시 고객사 백엔드가
워크스페이스 identity secret으로 서명해야 하며, 앱에 secret을 넣으면 안 됩니다.

---

## English quick start

```dart
final cdp = MsgmcpCdp(MsgmcpConfig(publishableKey: 'pk_…', appId: 'com.example.shop'));
cdp.setConsent(analytics: true);
cdp.track('product.view', properties: {'sku': 'A-100'});
cdp.identify('user-42', token: tokenFromBackend, traits: {'plan': 'pro'});
cdp.reset(); // on logout
await cdp.flush();
```

- `appId` is required: it is sent as `Msgmcp-App-Id` and must be in the key's `allowed_app_ids`.
  Pass it yourself or from `package_info_plus` if the app already uses it.
- The client registers as a `WidgetsBindingObserver` and flushes on `AppLifecycleState.paused`;
  pass `flushOnBackground: false` to opt out. Call `dispose()` to stop timers and the observer.
- `storage` defaults to `SharedPreferencesStorage`; implement `MsgmcpStorage` to use another store.
- `timezone` is sent only when given (Dart cannot read the IANA zone portably, e.g. use
  `flutter_timezone`); `locale` defaults to the platform locale.

## Behaviour

| Area | Behaviour |
| --- | --- |
| Consent | pending: memory only, nothing written or sent; granted: anonymous id, token and queue persisted, sending starts, one `identify` with `consent.analytics GRANTED`; denied: queue, stored anonymous id and token deleted, later calls ignored |
| Queue | max 500 items (oldest dropped, `queue_overflow`); persisted as JSON under `msgmcp:q`, writes coalesced per key |
| Flush | every 5 s, at 20 queued events, on `paused`, and on `flush()`; batches cut by `splitBatch` (100 items, 65,536 bytes) |
| Retry | network errors and timeouts (30 s), 5xx and 429 except `profile_cap_reached`; `min(60000, 1000·2^attempt)` ms with equal jitter, raised by `Retry-After`; other statuses drop the batch (`batch_dropped`) |
| Clock | items the server would reject `too_old` (30 days, or 34 days raw) are dropped locally |
| Identity | `user_id` only while the token has > 30 s left; `401 identity_token_invalid` forgets the token and re-queues the batch once without `user_id`/traits |
| Item results | quiet codes (`event_name_unregistered`, `invalid_event_id`, `dropped_consent`, `too_old`) reported once per code as `server_dropped`, others as `item_rejected`; never retried |
| Bodies | written by a serializer that matches JavaScript's `JSON.stringify` byte for byte (Dart writes `1.0` where JavaScript writes `1`), so the contract's byte limits hold exactly |
| Context | `library.name` is `msgmcp-ios` / `msgmcp-android` by platform (the names the server maps to its ios/android source), `library.version` `0.1.0+flutter`; app id/version/build, OS, locale, time zone; no IP, user agent or device model |

## Unverified

- Real devices. The lifecycle observer is exercised with `TestWidgetsFlutterBinding` only.
- A background flush may be cut short by the OS: pure Dart cannot request extra background time.
  Unsent events stay in the persisted queue for the next launch.
- `SharedPreferences` on device; the tests use its in-memory mock.
