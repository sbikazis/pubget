import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/retry.dart';

Failure _map(Object error) => error is Failure ? error : const UnknownError();

void main() {
  group('runWithRetry safety', () {
    test('does not retry an unsafe operation after an ambiguous timeout', () async {
      var calls = 0;
      await expectLater(
        runWithRetry<int>(
          () async {
            calls++;
            throw TimeoutException('response timed out');
          },
          mapError: _map,
          attemptTimeout: const Duration(milliseconds: 1),
          delay: (_) async {},
        ),
        throwsA(isA<TimeoutException>()),
      );
      expect(calls, 1);
    });

    test('retries an explicitly idempotent transient operation', () async {
      var calls = 0;
      final waits = <Duration>[];
      final result = await runWithRetry<int>(
        () async {
          calls++;
          if (calls < 3) throw const UnavailableError();
          return 42;
        },
        mapError: _map,
        retrySafe: true,
        delay: (duration) async => waits.add(duration),
      );

      expect(result, 42);
      expect(calls, 3);
      expect(waits, hasLength(2));
      expect(waits[1], greaterThan(waits[0]));
    });

    test('never retries permission or validation failures', () async {
      var calls = 0;
      await expectLater(
        runWithRetry<void>(
          () async {
            calls++;
            throw const PermissionError();
          },
          mapError: _map,
          retrySafe: true,
          delay: (_) async {},
        ),
        throwsA(isA<PermissionError>()),
      );
      expect(calls, 1);
    });

    test('clamps attempts to a finite ceiling', () async {
      var calls = 0;
      await expectLater(
        runWithRetry<void>(
          () async {
            calls++;
            throw const UnavailableError();
          },
          mapError: _map,
          retrySafe: true,
          maxAttempts: 1000000,
          delay: (_) async {},
        ),
        throwsA(isA<UnavailableError>()),
      );
      expect(calls, kMaxRetryAttempts);
    });

    test('attempt timeout is converted to a retryable timeout failure', () async {
      var calls = 0;
      final result = await runWithRetry<int>(
        () async {
          calls++;
          if (calls == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          return 7;
        },
        mapError: _map,
        retrySafe: true,
        attemptTimeout: const Duration(milliseconds: 1),
        delay: (_) async {},
      );

      expect(result, 7);
      expect(calls, 2);
    });
  });
}
