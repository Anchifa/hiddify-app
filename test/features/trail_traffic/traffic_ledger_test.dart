import 'dart:convert';
import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/trail_traffic/traffic_ledger.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:shared_preferences/shared_preferences.dart';

OutboundGroupList counters(int value, {int second = 0, int awg = 0, int xray = 0}) {
  final group = OutboundGroup(
    items: [
      for (final (tag, type, n) in [
        ('secretA', 'Hysteria2', value),
        ('secretB', 'Hysteria 2', second),
        ('secretC', 'VLESS · TLS', xray),
        ('secretD', 'Awg', awg),
        ('secretE', 'Direct', 123456),
        ('secretF', 'Other', 654321),
      ])
        OutboundInfo(tag: tag, type: type, download: Int64(n), upload: Int64(2 * n)),
      OutboundInfo(tag: 'parent', type: 'VLESS', isGroup: true, download: Int64(123456)),
    ],
  );
  return OutboundGroupList(items: [group, group]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  late TrafficLedger ledger;
  final now = DateTime.utc(2027, 1, 1, 20, 59);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    ledger = TrafficLedger(prefs, 'scope');
  });
  test('survives reopening, duplicate groups, inactive exits, switches and resets', () async {
    await ledger.record(counters(300, second: 20), now);
    ledger = TrafficLedger(prefs, 'scope');
    await ledger.record(counters(0), now);
    await ledger.record(counters(320, second: 20, xray: 30, awg: 50), now);
    await ledger.record(counters(10, second: 30, xray: 30, awg: 50), now);
    expect(ledger.pending(now).single, {
      'day': '2027-01-01',
      'hy': [360, 720],
      'xray': [30, 60],
      'awg': [50, 100],
    });
    expect(prefs.getString(ledger.key), isNot(contains('secret')));
    await ledger.record(counters(800), now, fresh: true);
    expect(ledger.pending(now).single['hy'], [1160, 2320]);
  });
  test('old acknowledgment cannot erase new bytes or another subscription', () async {
    await ledger.record(counters(20), now);
    final old = ledger.pending(now).single;
    await ledger.record(counters(23), now);
    await ledger.acknowledge(old);
    expect(ledger.pending(now).single['hy'], [23, 46]);
    expect(TrafficLedger(prefs, 'different').pending(now), isEmpty);
    await ledger.acknowledge(ledger.pending(now).single);
    expect(ledger.today(now), (bytes: (down: 23, up: 46), pending: false));
    expect(ledger.pending(now), isEmpty);
    await ledger.record(counters(29), now);
    expect(ledger.pending(now).single['hy'], [29, 58]);
  });
  test('Moscow midnight, subscription change and expiration', () async {
    await ledger.record(counters(20), now, baseline: true);
    expect(ledger.pending(now), isEmpty);
    await ledger.record(counters(25), now);
    final later = now.add(const Duration(minutes: 1));
    await ledger.record(counters(28), later);
    final batch = ledger.pending(later);
    expect(batch.first['hy'], [5, 10]);
    expect(batch.last['hy'], [3, 6]);
    expect(batch.last['day'], '2027-01-02');
    expect(jsonEncode(batch), isNot(contains('secret')));
    expect(ledger.pending(later.add(const Duration(days: 35))), isEmpty);
  });
}
