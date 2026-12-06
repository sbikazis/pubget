import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/api/core_read_worker_client.dart';
import 'package:pubget/core/errors/failure.dart';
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
        'ok': true,
        'tier': 'premium',
        'expiresAtMs': 1798761600000,
        'expiresAt': '2027-01-01T00:00:00.000Z',
      },
    });
    final repository = FirebaseEconomyRepository(workerClient: worker);

    final premium = await repository.getPremium();
    expect(premium.valueOrNull?.isActive, isTrue);
    final purchase = await repository.purchaseItem('frame-1');
    expect(purchase.isSuccess, isTrue);
    final redeemed = await repository.redeemPremiumCode('PUBGET-TEST');
    expect(redeemed.valueOrNull?.isActive, isTrue);

    expect(worker.calls.map((call) => call.$1), [
      '/callables/getPremiumEntitlement',
      '/callables/purchaseStoreItem',
      '/callables/redeemPremiumCode',
    ]);
    expect(worker.calls[1].$2, containsPair('itemId', 'frame-1'));
    expect(worker.calls[2].$2, containsPair('code', 'PUBGET-TEST'));
  });

  test('economy-specific Worker errors keep their domain meaning', () async {
    final repository = FirebaseEconomyRepository(
      workerClient: _FakeCoreReadWorker(
        const {},
        error: const CoreReadWorkerException(
          409,
          'Not enough coins.',
          code: 'insufficient_funds',
        ),
      ),
    );
    final result = await repository.purchaseItem('frame-1');
    expect(result.failureOrNull, isA<InsufficientFundsError>());
  });

  test('Worker 503 is unavailable, not an offline/network failure', () async {
    final repository = FirebaseEconomyRepository(
      workerClient: _FakeCoreReadWorker(
        const {},
        error: const CoreReadWorkerException(503, 'Database service unavailable.'),
      ),
    );
    final result = await repository.getPremium();
    expect(result.failureOrNull, isA<UnavailableError>());
  });
}

final class _FakeCoreReadWorker implements CoreReadWorkerClient {
  _FakeCoreReadWorker(this.responses, {this.error});

  final Map<String, Map<String, dynamic>> responses;
  final Object? error;
  final List<(String, Map<String, dynamic>?)> calls = [];

  @override
  Future<Map<String, dynamic>> post(
    String path, [
    Map<String, dynamic>? payload,
  ]) async {
    calls.add((path, payload));
    if (error != null) throw error!;
    return responses[path] ?? <String, dynamic>{};
  }
}
