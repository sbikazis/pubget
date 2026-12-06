
import '../../../core/api/core_read_worker_client.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../models/economy_models.dart';
import 'economy_repository.dart';

final class FirebaseEconomyRepository implements EconomyRepository {
  FirebaseEconomyRepository({CoreReadWorkerClient? workerClient})
    : _workerClient = workerClient ?? HttpCoreReadWorkerClient.forFirebase();
  final CoreReadWorkerClient _workerClient;

  @override
  Future<Result<EconomySnapshot>> getEconomy() => _guard(() async {
    final data = await _workerClient.post('/core/economy');
    return _snapshotFrom(data);
  });

  @override
  Future<Result<List<EconomyTransaction>>> getTransactions() =>
      _guard(() async {
        final raw = await _workerClient.post('/core/economy/transactions');
        final items = raw['items'] is List
            ? (raw['items'] as List)
            : const <Object?>[];
        return items
            .whereType<Map>()
            .map(
              (item) => EconomyTransaction.fromMap(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList(growable: false);
      });

  @override
  Future<Result<PremiumEntitlement>> getPremium() => _guard(() async {
    final data = await _workerClient.post('/callables/getPremiumEntitlement');
    return PremiumEntitlement.fromMap(_map(data));
  });

  @override
  Future<Result<PremiumEntitlement>> restorePremium() => _guard(() async {
    final data = await _workerClient.post('/callables/restorePremiumPurchases');
    return PremiumEntitlement.fromMap(_map(data));
  });

  @override
  Future<Result<void>> purchaseItem(String itemId) =>
      _call('purchaseStoreItem', {'itemId': itemId});

  @override
  Future<Result<void>> equipItem(String itemId) =>
      _call('equipCosmetic', {'itemId': itemId});

  @override
  Future<Result<void>> unequipSlot(String slot) =>
      _call('unequipCosmetic', {'slot': slot});

  @override
  Future<Result<void>> claimReferral() =>
      _call('claimEconomyReward', {'source': 'referral'});

  @override
  Future<Result<PremiumEntitlement>> redeemPremiumCode(String code) =>
      _guard(() async {
        final data = await _workerClient.post(
          '/callables/redeemPremiumCode',
          {'code': code},
        );
        final entitlement = _map(data);
        return PremiumEntitlement.fromMap({
          ...entitlement,
          'status': 'active',
          'adFree': true,
        });
      });

  Future<Result<void>> _call(String name, Map<String, dynamic> data) =>
      _guard(() async {
        await _workerClient.post('/callables/$name', data);
      });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success<T>(
        await runWithRetry(action, mapError: _economyFailure),
      );
    } on Object catch (error) {
      return FailureResult<T>(_economyFailure(error));
    }
  }

  EconomySnapshot _snapshotFrom(Object? raw) {
    final data = _map(raw);
    final balance = CoinBalance.fromMap(_map(data['balance']));
    final premium = PremiumEntitlement.fromMap(_map(data['premium']));
    final catalog = _list(data['catalog'])
        .map((item) => StoreItem.fromMap(_map(item)))
        .toList(growable: false);
    final inventory = _list(data['inventory'])
        .map((item) => InventoryItem.fromMap(_map(item)))
        .toList(growable: false);
    return EconomySnapshot(
      balance: balance,
      premium: premium,
      catalog: catalog,
      inventory: inventory,
      equipped: EquippedCosmetics.fromMap(_map(data['equipped'])),
    );
  }

  Map<String, dynamic> _map(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return <String, dynamic>{};
  }

  List<Object?> _list(Object? value) =>
      value is List ? List<Object?>.from(value) : const <Object?>[];
}

Failure _economyFailure(Object error) {
  if (error is CoreReadWorkerException) {
    final code = error.code;
    final message = error.message;
    if (code != null) {
      return switch (code) {
        'insufficient_funds' => InsufficientFundsError(
          message.isNotEmpty ? message : 'You do not have enough coins.',
        ),
        'already_owned' || 'already-exists' => AlreadyOwnedError(
          message.isNotEmpty ? message : 'You already own this item.',
        ),
        'premium_required' => PremiumRequiredError(
          message.isNotEmpty ? message : 'Premium is required for this item.',
        ),
        'item_unavailable' => ItemUnavailableError(
          message.isNotEmpty ? message : 'This item is not available.',
        ),
        'not_eligible' => NotEligibleError(
          message.isNotEmpty ? message : 'You are not eligible for this action.',
        ),
        'rate_limited' || 'resource-exhausted' => RateLimitedError(
          message.isNotEmpty ? message : 'Too many requests. Please wait a moment.',
        ),
        'aborted' => TransactionConflictError(
          message.isNotEmpty ? message : 'Please try that purchase again.',
        ),
        'unauthenticated' || 'permission-denied' || 'unauthorized' =>
          PermissionError(message.isNotEmpty ? message : "You don't have permission."),
        'not-found' => NotFoundError(message.isNotEmpty ? message : 'Not found.'),
        _ => mapFirebaseFailure(error, message: 'That economy action failed.'),
      };
    }
  }
  return mapFirebaseFailure(error, message: 'That economy action failed.');
}

