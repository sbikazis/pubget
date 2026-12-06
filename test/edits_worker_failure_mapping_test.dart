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
}
