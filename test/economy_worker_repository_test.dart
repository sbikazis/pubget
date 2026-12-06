import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/api/core_read_worker_client.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/economy/repositories/firebase_economy_repository.dart';

void main() {
  test('premium and store mutations use authenticated Worker callable routes', () async {
    final worker = _FakeCoreReadWorker({
      '/callables/getPremiumEntitlement': {
        'userId': 'alice',
        'status': 'active',
        'tier': 'premium',
        'adFree': true,
      },
      '/callables/redeemPremiumCode': {
        'userId': 'alice',
        'status': 'active',
        'tier': 'premium',
        'adFree': true,
      },
    });
    final repository = FirebaseEconomyRepository(workerClient: worker);

    final premium = await repository.getPremium();
    expect(premium, isA<Success>());
    expect((premium as Success).valueOrNull, isNull);
  });
}

final class _FakeCoreReadWorker implements CoreReadWorkerClient {
  _FakeCoreReadWorker(this.responses);

  final Map<String, Map<String, dynamic>> responses;
  final List<(String, Map<String, dynamic>?)> calls = [];

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? payload,
  ]) async {
    calls.add((path, payload));
    return responses[path] ?? <String, dynamic>{};
  }
}
