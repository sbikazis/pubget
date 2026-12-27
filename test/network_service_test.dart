import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/network/network_service.dart';

void main() {
  test('network service publishes confirmed link changes and recovers', () async {
    var online = true;
    final links = StreamController<bool>.broadcast();
    final service = NetworkService(
      probe: () async => online,
      linkChanges: links.stream,
      initialLinkState: () async => true,
    );

    service.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(service.status, NetworkStatus.online);
    expect(service.isOnline, isTrue);
    expect(service.isOffline, isFalse);

    online = false;
    links.add(false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(service.status, NetworkStatus.offline);
    expect(service.isOffline, isTrue);

    online = true;
    links.add(true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(service.status, NetworkStatus.online);
    expect(service.isOnline, isTrue);

    await links.close();
    service.dispose();
  });

  test('network service treats probe failures as unverified, not offline', () async {
    final service = NetworkService(
      probe: () async => throw StateError('probe failed'),
    );

    await service.refresh();

    expect(service.status, NetworkStatus.unknown);
    expect(service.isOffline, isFalse);
    expect(service.canAttemptNetworkRequest, isTrue);
    service.dispose();
  });

  test('network service times out a probe that never completes', () async {
    final service = NetworkService(
      probe: () => Completer<bool>().future,
      probeTimeout: const Duration(milliseconds: 1),
    );

    await service.refresh();

    expect(service.hasResolved, isTrue);
    expect(service.status, NetworkStatus.unknown);
    expect(service.isOffline, isFalse);
    service.dispose();
  });

  test('concurrent refresh calls share one probe', () async {
    final completer = Completer<bool>();
    var calls = 0;
    final service = NetworkService(
      probe: () {
        calls += 1;
        return completer.future;
      },
    );

    final first = service.refresh();
    final second = service.refresh();
    expect(calls, 1);

    completer.complete(true);
    await Future.wait(<Future<void>>[first, second]);

    expect(service.isOnline, isTrue);
    expect(calls, 1);
    service.dispose();
  });

  test('network service ignores late completion after disposal', () async {
    final completer = Completer<bool>();
    final service = NetworkService(probe: () => completer.future);

    final refresh = service.refresh();
    service.dispose();
    completer.complete(true);

    await refresh;
    expect(service.hasResolved, isFalse);
  });

  test('a failed probe with a live link is unverified, not offline', () async {
    final links = StreamController<bool>.broadcast();
    final service = NetworkService(
      probe: () async => false,
      linkChanges: links.stream,
      initialLinkState: () async => true,
    );

    service.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    expect(service.status, NetworkStatus.unknown);
    expect(service.isOffline, isFalse);
    expect(service.isLikelyOnline, isTrue);
    expect(service.canAttemptNetworkRequest, isTrue);

    links.add(false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(service.status, NetworkStatus.offline);
    expect(service.isLikelyOnline, isFalse);

    await links.close();
    service.dispose();
  });

  test('network service stays unresolved and does not claim offline at startup', () {
    final service = NetworkService(probe: () async => true);

    expect(service.hasResolved, isFalse);
    expect(service.isChecking, isTrue);
    expect(service.status, NetworkStatus.unknown);
    expect(service.isOffline, isFalse);
    expect(service.isOnline, isFalse);
    expect(service.canAttemptNetworkRequest, isTrue);

    service.dispose();
  });
}
