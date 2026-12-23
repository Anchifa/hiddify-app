import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/profile/notifier/profiles_update_notifier.dart';

void main() {
  test('a profile failing its updates for 3 days is marked stale', () {
    final now = DateTime(2026, 11, 4, 12);
    bool isStale(Duration? failing) =>
        ForegroundProfilesUpdateNotifier.isStale(failing == null ? null : now.subtract(failing), now);
    expect(isStale(null), isFalse);
    expect(isStale(const Duration(days: 2, hours: 23)), isFalse);
    expect(isStale(const Duration(days: 3)), isTrue);
    expect(isStale(const Duration(days: 10)), isTrue);
  });

  test('a failing profile counts from when its update fell due after the last success', () {
    final lastSuccess = DateTime(2026, 10);
    expect(
      ForegroundProfilesUpdateNotifier.failingSince(lastSuccess, const Duration(hours: 12)),
      DateTime(2026, 10, 1, 12),
    );
    expect(ForegroundProfilesUpdateNotifier.failingSince(lastSuccess, null), lastSuccess);
    // broken for a month: is stale on the first failed run
    expect(
      ForegroundProfilesUpdateNotifier.isStale(
        ForegroundProfilesUpdateNotifier.failingSince(lastSuccess, const Duration(hours: 12)),
        DateTime(2026, 11, 6),
      ),
      isTrue,
    );
    // a long interval still gets three days of retries after it fell due
    expect(
      ForegroundProfilesUpdateNotifier.isStale(
        ForegroundProfilesUpdateNotifier.failingSince(lastSuccess, const Duration(days: 7)),
        DateTime(2026, 10, 9),
      ),
      isFalse,
    );
  });

  test('stale subscriptions retry every six hours, including after a long outage', () {
    final now = DateTime.utc(2026, 12, 22);
    final since = now.subtract(const Duration(days: 30));
    const due = ForegroundProfilesUpdateNotifier.retryDue;
    expect(due(since, null, now), isTrue);
    expect(due(since, now.subtract(const Duration(hours: 5, minutes: 59)), now), isFalse);
    expect(due(since, now.subtract(const Duration(hours: 6)), now), isTrue);
    expect(due(since, now.add(const Duration(hours: 1)), now), isTrue);
    expect(due(now.subtract(const Duration(days: 2)), now, now), isTrue);
    expect(due(null, now, now), isTrue);
  });
}
