import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/features/trail_traffic/traffic_snapshot.dart';
import 'package:hiddify/features/trail_traffic/traffic_tile.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:material_ui/material_ui.dart';

OutboundInfo exitInfo(String tag, String type, int n, {bool group = false}) =>
    OutboundInfo(tag: tag, type: type, upload: Int64(n), download: Int64(2 * n), isGroup: group);

TrafficSnapshot sample(List<OutboundInfo> items) => TrafficSnapshot(
  SystemInfo(uplinkTotal: Int64(100), downlinkTotal: Int64(200)),
  OutboundGroupList(
    items: [
      OutboundGroup(items: items),
      OutboundGroup(items: items),
    ],
  ),
);

void main() {
  test('counts distinct exits of the same protocol once across groups', () {
    final snapshot = sample([
      exitInfo('automatic', 'Hysteria2', 200, group: true),
      exitInfo('server-a', 'Hysteria2', 10),
      exitInfo('server-b §hide§', 'Hysteria2', 20),
      exitInfo('server-c', 'VLESS · XHTTP · REALITY', 15),
      exitInfo('server-d', 'Awg', 5),
      exitInfo('local', 'Direct', 30),
      exitInfo('future', 'Unknown', 8),
    ]);
    expect(snapshot.exits, hasLength(6));
    expect(snapshot.vpn, (up: 50, down: 100));
    expect(snapshot.difference, (up: 12, down: 24));
  });

  test('missing counters do not imply zero VPN usage', () {
    expect(sample([]).vpn, isNull);
    expect(sample([exitInfo('a', 'VLESS', 0)]).vpn, isNull);
    expect(sample([exitInfo('local', 'Direct', 20)]).vpn, isNull);
    expect(sample([exitInfo('a', 'VLESS', 101)]).difference, (up: -1, down: -2));
  });

  testWidgets('refresh replaces the snapshot and does not display raw tags', (tester) async {
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: TrafficDialog(
          read: () async {
            reads++;
            return sample([exitInfo('private-tag', 'Hysteria2', reads)]);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('private-tag'), findsNothing);
    expect(find.textContaining('↓ 2 Б'), findsNWidgets(2));
    await tester.tap(find.text('Обновить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('↓ 4 Б'), findsNWidgets(2));
    expect(reads, 2);
  });
}
