import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/features/edits/repositories/firebase_edits_repository.dart';
import 'package:pubget/features/groups/repositories/group_worker_client.dart';

void main() {
  group('Edits Worker HTTP failures', () {
    test('maps authentication and authorization failures to permission errors', () {
      expect(mapEditException(const GroupWorkerException(401, 'expired')), isA<PermissionError>());
      expect(mapEditException(const GroupWorkerException(403, 'forbidden')), isA<PermissionError>());
    });

    test('maps rate limits and missing media to their domain failures', () {
      expect(mapEditException(const GroupWorkerException(429, 'slow down')), isA<RateLimitedError>());
      expect(mapEditException(const GroupWorkerException(404, 'missing')), isA<NotFoundError>());
    });

    test('maps Worker outages to unavailable, not offline or unknown', () {
      expect(mapEditException(const GroupWorkerException(503, 'service unavailable')), isA<UnavailableError>());
      expect(mapEditException(const GroupWorkerException(500, 'internal')), isA<UnavailableError>());
    });

    test('maps invalid requests to validation errors', () {
      expect(mapEditException(const GroupWorkerException(400, 'bad request')), isA<ValidationError>());
    });
  });

  group('Edits callable failures never claim the device is offline', () {
    test('maps callable unavailable to an outage, not a network failure', () {
      final failure = mapEditException(
        FirebaseFunctionsException(code: 'unavailable', message: 'cold start'),
      );
      expect(failure, isA<UnavailableError>());
      expect(failure, isNot(isA<NetworkError>()));
    });

    test('maps callable deadline-exceeded to a timeout, not a network failure', () {
      final failure = mapEditException(
        FirebaseFunctionsException(code: 'deadline-exceeded', message: 'slow'),
      );
      expect(failure, isA<TimeoutError>());
      expect(failure, isNot(isA<NetworkError>()));
    });

    test('keeps genuine transport failures as network errors', () {
      expect(
        mapEditException(
          FirebaseFunctionsException(
            code: 'network-request-failed',
            message: 'transport failed',
          ),
        ),
        isA<NetworkError>(),
      );
      expect(
        mapEditException(const SocketException('connection reset')),
        isA<NetworkError>(),
      );
    });
  });
}
