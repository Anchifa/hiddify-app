import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:hiddify/features/trail_traffic/traffic_snapshot.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:shared_preferences/shared_preferences.dart';

String trafficDay(DateTime now) => now.toUtc().add(const Duration(hours: 3)).toIso8601String().substring(0, 10);

/// One local checkpoint per subscription. Only daily protocol totals leave the device.
class TrafficLedger {
  TrafficLedger(this.prefs, String scope) : key = 'trail_traffic_v1_$scope';
  final SharedPreferences prefs;
  final String key;

  ({Volume bytes, bool pending})? today(DateTime now) {
    final row = (_read()['days'] as Map)[trafficDay(now)] as Map?;
    if (row == null) return null;
    var down = 0;
    var up = 0;
    for (final p in ['hy', 'xray', 'awg']) {
      final pair = row[p] as List;
      down += pair[0] as int;
      up += pair[1] as int;
    }
    return (bytes: (down: down, up: up), pending: row['dirty'] == true);
  }

  Map<String, dynamic> _read() => jsonDecode(prefs.getString(key) ?? '{"last":{},"days":{}}') as Map<String, dynamic>;

  static Map<String, Object> _payload(String day, Map<String, dynamic> row) => {
    'day': day,
    for (final p in ['hy', 'xray', 'awg']) p: row[p] as Object,
  };

  List<Map<String, Object>> pending(DateTime now) {
    final days = _read()['days'] as Map<String, dynamic>;
    final edge = trafficDay(now.subtract(const Duration(days: 34)));
    return [
      for (final day in days.keys.toList()..sort())
        if (day.compareTo(edge) >= 0 && day.compareTo(trafficDay(now)) <= 0 && (days[day] as Map)['dirty'] == true)
          _payload(day, days[day] as Map<String, dynamic>),
    ];
  }

  Future<void> acknowledge(Map<String, Object> sent) async {
    final state = _read();
    final day = sent['day']! as String;
    final row = (state['days'] as Map)[day] as Map<String, dynamic>?;
    // A newer sample may have arrived while this HTTPS request was in flight.
    if (row == null || jsonEncode(_payload(day, row)) != jsonEncode(sent)) return;
    row['dirty'] = false;
    await prefs.setString(key, jsonEncode(state));
  }

  Future<void> record(OutboundGroupList groups, DateTime now, {bool fresh = false, bool baseline = false}) async {
    final state = _read();
    final last = state['last'] as Map<String, dynamic>;
    final days = state['days'] as Map<String, dynamic>;
    final day = trafficDay(now);
    final edge = trafficDay(now.subtract(const Duration(days: 34)));
    days.removeWhere((k, _) => k.compareTo(edge) < 0);
    if (fresh || baseline) last.clear();
    final row =
        (days[day] ??= <String, dynamic>{
              'hy': [0, 0],
              'xray': [0, 0],
              'awg': [0, 0],
              'dirty': false,
            })
            as Map<String, dynamic>;
    final seen = <String>{};
    for (final item in groups.items.expand((g) => g.items)) {
      if (item.isGroup || item.tag.isEmpty || !seen.add(item.tag)) continue;
      final protocol = switch (RouteKind.parse(item.type)) {
        RouteKind.hysteria => 'hy',
        RouteKind.vless => 'xray',
        RouteKind.awg => 'awg',
        _ => null,
      };
      if (protocol == null) continue;
      final id = sha256.convert(utf8.encode('$key\n$protocol\n${item.tag}')).toString();
      final current = [item.download.toInt(), item.upload.toInt()];
      if (current.any((b) => b < 0)) continue;
      final previous = last[id] as List?;
      // A momentarily unavailable Clash API can return zero for every exit.
      if (current[0] == 0 && current[1] == 0) continue;
      last[id] = current;
      if (baseline) continue;
      final reset = previous == null || current[0] < (previous[0] as int) || current[1] < (previous[1] as int);
      for (var i = 0; i < 2; i++) {
        final delta = current[i] - (reset ? 0 : previous[i] as int);
        if (delta > 0) {
          final pair = row[protocol] as List;
          pair[i] = (pair[i] as int) + delta;
          row['dirty'] = true;
        }
      }
    }
    final encoded = jsonEncode(state);
    if (encoded != prefs.getString(key) && !await prefs.setString(key, encoded)) {
      throw StateError('Traffic checkpoint failed');
    }
  }
}
