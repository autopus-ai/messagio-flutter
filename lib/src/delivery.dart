import 'package:http/http.dart' as http;

import 'config.dart';
import 'plan.dart';
import 'queue.dart';
import 'rules/batching.dart';
import 'transport.dart';

/// Retry bookkeeping that outlives one flush.
class DeliveryState {
  int attempt = 0;
  int backoffUntil = 0;
  void Function()? cancelRetry;

  /// Quiet server codes already reported this session; each is reported once.
  final Set<String> reported = {};
}

/// Everything one flush needs from the client.
class Delivery {
  Delivery({
    required this.queue,
    required this.state,
    required this.config,
    required this.client,
    required this.url,
    required this.report,
    required this.identity,
    required this.forgetToken,
    required this.retry,
    required this.active,
  });

  final EventQueue queue;
  final DeliveryState state;
  final MsgmcpConfig config;
  final http.Client client;
  final Uri url;
  final void Function(MsgmcpDiagnostic) report;
  final Identity? Function() identity;
  final void Function() forgetToken;
  final void Function() Function(Duration delay) retry;
  final bool Function() active;
}

/// Sends the queue in contract-sized batches until it is empty, a batch must wait for a
/// retry, or consent is withdrawn. Each batch is planned right before it is sent, so a token
/// forgotten after a 401 never rides along with the next one.
Future<void> deliver(Delivery run) async {
  while (run.active() && run.queue.length > 0) {
    final plan = makePlan(
      run.queue.entries,
      run.identity(),
      run.config.now(),
      run.report,
    );
    run.queue.remove(plan.drop);
    if (plan.entries.isEmpty) {
      if (plan.drop.isNotEmpty) continue;
      return;
    }
    // A diagnostic callback during planning may have revoked consent.
    if (!run.active()) return;
    final result = await post(
      run.client,
      run.url,
      run.config.appId,
      plan.body,
      run.config.requestTimeout,
    );
    if (!run.active() || !_apply(run, plan, result)) return;
  }
}

/// Handles one answer; false means the loop must stop and wait for a retry.
bool _apply(Delivery run, Plan plan, SendResult result) {
  final ids = {for (final entry in plan.entries) entry.id};
  if (result.status >= 200 && result.status < 300) {
    run.state
      ..attempt = 0
      ..backoffUntil = 0;
    run.queue.remove(ids);
    _rejected(run, plan.entries, result.rejected);
    return true;
  }
  if (result.status == 401 && result.code == 'identity_token_invalid') {
    run.report(const MsgmcpDiagnostic('identity_token_rejected'));
    run.forgetToken();
    // Re-queue each item once without identity so it still reaches the anonymous profile.
    run.queue.remove({
      for (final entry in plan.entries)
        if (entry.retried) entry.id,
    });
    run.queue.replace([
      for (final entry in plan.entries)
        if (!entry.retried) Entry(stripIdentity(entry.item), retried: true),
    ]);
    return true;
  }
  if (result.retryable) {
    final delay = backoffDelay(
      run.state.attempt++,
      run.config.random(),
      result.retryAfterMs,
    );
    run.state.backoffUntil = run.config.now() + delay.round();
    run.report(
      MsgmcpDiagnostic(
        'retry_scheduled',
        detail: {'attempt': run.state.attempt, 'delayMs': delay},
      ),
    );
    run.state.cancelRetry = run.retry(Duration(milliseconds: delay.round()));
    return false;
  }
  run.queue.remove(ids);
  run.report(
    MsgmcpDiagnostic(
      'batch_dropped',
      detail: {
        'status': result.status,
        'code': result.code,
        'count': ids.length,
      },
    ),
  );
  return true;
}

// Rejected items already left the queue and are never retried. Quiet codes are the person's
// choice or need a console change, so each is reported once; anything else every time.
void _rejected(Delivery run, List<Entry> entries, List<(int, String)> answers) {
  for (final (index, code) in answers) {
    final eventId =
        index >= 0 && index < entries.length ? entries[index].id : null;
    if (!quietCodes.contains(code)) {
      run.report(
        MsgmcpDiagnostic('item_rejected', eventId: eventId, detail: code),
      );
    } else if (run.state.reported.add(code)) {
      run.report(MsgmcpDiagnostic('server_dropped', detail: code));
    }
  }
}
