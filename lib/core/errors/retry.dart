import 'dart:async';

import 'failure.dart';

/// Classifies a thrown error into a [Failure]. It must be pure, because
/// [runWithRetry] calls it on every attempt to decide whether to retry.
typedef FailureMapper = Failure Function(Object error);

/// Default number of total attempts (initial try plus retries).
const int kDefaultMaxRetryAttempts = 3;

/// Hard ceiling prevents callers from accidentally creating retry loops.
const int kMaxRetryAttempts = 5;

/// Bounded exponential backoff steps in milliseconds (retry 1, 2, 3, ...).
const List<int> _retryBackoffMs = <int>[300, 900, 2200, 5000];

/// Transient failures that may be retried *when the operation is idempotent*.
bool isTransientFailure(Failure failure) =>
    failure is NetworkError ||
    failure is TimeoutError ||
    failure is UnavailableError ||
    failure is RateLimitedError ||
    failure is TransactionConflictError;

/// Runs an operation with an optional per-attempt timeout and bounded backoff.
///
/// [retrySafe] must only be true for reads or writes protected by a stable
/// idempotency key/server-side deduplication. It defaults to false because a
/// timeout does not prove that the server did not commit a write.
///
/// [maxAttempts] includes the initial attempt and is clamped to
/// [kMaxRetryAttempts]. Non-transient failures and unsafe operations surface
/// immediately. A timed-out future is not cancelled; callers must not use this
/// wrapper for non-idempotent writes.
Future<T> runWithRetry<T>(
  Future<T> Function() action, {
  required FailureMapper mapError,
  bool retrySafe = false,
  int maxAttempts = kDefaultMaxRetryAttempts,
  Duration? attemptTimeout,
  Future<void> Function(Duration delay)? delay,
}) async {
  final attempts = maxAttempts.clamp(1, kMaxRetryAttempts).toInt();
  final wait = delay ?? Future<void>.delayed;
  var attempt = 0;

  while (true) {
    try {
      final operation = Future<T>.sync(action);
      return attemptTimeout == null
          ? await operation
          : await operation.timeout(attemptTimeout);
    } on Object catch (error, stackTrace) {
      attempt += 1;
      final failure = error is TimeoutException
          ? const TimeoutError()
          : mapError(error);
      if (!retrySafe || attempt >= attempts || !isTransientFailure(failure)) {
        Error.throwWithStackTrace(error, stackTrace);
      }

      final base = _retryBackoffMs[
          (attempt - 1).clamp(0, _retryBackoffMs.length - 1).toInt()];
      final jitter = (base * 0.2 * ((attempt * 47) % 100) / 100).round();
      await wait(Duration(milliseconds: base + jitter));
    }
  }
}
