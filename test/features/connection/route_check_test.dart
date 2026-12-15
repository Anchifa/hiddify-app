import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:hiddify/features/connection/model/connection_status.dart';
import 'package:hiddify/features/connection/model/route_check.dart';
import 'package:hiddify/features/connection/notifier/connection_notifier.dart';
import 'package:hiddify/features/proxy/active/active_proxy_notifier.dart';
import 'package:hiddify/features/proxy/data/proxy_data_providers.dart';
import 'package:hiddify/features/proxy/data/proxy_repository.dart';
import 'package:hiddify/features/proxy/model/proxy_failure.dart';
import 'package:hiddify/hiddifycore/generated/google/protobuf/timestamp.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  final start = DateTime.utc(2026, 12, 15);
  OutboundInfo server(String tag, int delay, int seconds) => OutboundInfo(
    tag: tag,
    urlTestDelay: delay,
    urlTestTime: Timestamp.fromDateTime(start.add(Duration(seconds: seconds))),
  );
  OutboundGroup group(String tag, OutboundInfo selected) =>
      OutboundGroup(tag: tag, selected: selected.tag, items: [selected]);
  OutboundInfo nested(String tag) => OutboundInfo(tag: tag, isGroup: true);

  test('follows select through nested groups to the hidden fallback member', () {
    final active = server('hidden', 80, 1);
    final list = OutboundGroupList(
      items: [
        group('other', server('unused', 20, 1)),
        group('select', nested('lowest')),
        group('lowest', nested('cascade')),
        group('cascade', active),
      ],
    );
    expect(selectedServer(list), same(active));
    active.resting = true;
    expect(selectedServer(list), isNull);
  });

  test('cycles, missing groups and direct routes cannot prove VPN connectivity', () {
    for (final item in [
      nested('select'),
      nested('missing'),
      OutboundInfo(tag: 'direct §hide§'),
      OutboundInfo(tag: 'x', type: 'direct'),
    ]) {
      expect(selectedServer(OutboundGroupList(items: [group('select', item)])), isNull);
    }
  });

  testWidgets('requires a new result and recovers after failure without reconnect', (tester) async {
    final requests = <String>[];
    final results = <RouteResult>[];
    final check = RouteCheck(requests.add, results.add, now: () => start);
    check.update(server('a', 50, -1));
    check.update(server('a', 50, -1));
    check.update(server('a', 0, 1));
    expect(requests, ['a']);
    expect(results, [RouteResult.checking]);
    check.update(server('a', 65535, 2));
    expect(results.last, RouteResult.failed);
    await tester.pump(const Duration(seconds: 10));
    expect(requests, ['a', 'a']);
    check.update(server('a', 42, 12));
    check.update(server('a', 65535, 2));
    expect(results.last, RouteResult.working);
    check.update(server('b', 42, 12));
    expect(results.last, RouteResult.checking);
    await tester.pump(const Duration(seconds: 15));
    expect(results.last, RouteResult.unconfirmed);
    check.dispose();
    await tester.pump(const Duration(minutes: 1));
    expect(requests, ['a', 'a', 'b']);
  });

  testWidgets('no data ends checking, and a silent refresh expires a green result', (tester) async {
    final results = <RouteResult>[];
    final check = RouteCheck((_) {}, results.add, now: () => start);
    await tester.pump(const Duration(seconds: 15));
    expect(results.last, RouteResult.unconfirmed);
    check.update(server('a', 0, 0));
    check.update(server('a', 45, 1));
    expect(results.last, RouteResult.working);
    await tester.pump(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 15));
    expect(results.last, RouteResult.unconfirmed);
    check.dispose();
  });

  test('a successful launch is not a result, and disconnect wins over a late ping', () async {
    final statuses = StreamController<ConnectionStatus>();
    final groups = StreamController<OutboundGroupList>();
    final repo = _Repo();
    final container = ProviderContainer(
      overrides: [
        connectionNotifierProvider.overrideWith(() => _Connection(statuses.stream)),
        mainOutboundsNotifierProvider.overrideWith(() => _Main(groups.stream)),
        proxyRepositoryProvider.overrideWithValue(repo),
      ],
    );
    final display = container.listen(displayedConnectionProvider, (_, _) {});
    statuses.add(const Waiting());
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(display.read().value, isA<Waiting>());
    groups.add(OutboundGroupList(items: [group('select', OutboundInfo(tag: 'exit'))]));
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(repo.requested, ['exit']);
    expect(display.read().value, isA<Waiting>());
    void ping(int delay) {
      final result = OutboundInfo(
        tag: 'exit',
        urlTestDelay: delay,
        urlTestTime: Timestamp.fromDateTime(DateTime.now().toUtc().add(const Duration(seconds: 1))),
      );
      groups.add(OutboundGroupList(items: [group('select', result)]));
    }

    ping(52);
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(display.read().value, isA<Connected>());
    expect(container.read(connectionNotifierProvider).value, isA<Waiting>());
    statuses.add(const Disconnected());
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    ping(20);
    await Future<void>.delayed(Duration.zero);
    await container.pump();
    expect(display.read().value, isA<Disconnected>());
    container.dispose();
    await statuses.close();
    await groups.close();
  });
}

class _Connection extends ConnectionNotifier {
  _Connection(this.statuses);
  final Stream<ConnectionStatus> statuses;
  @override
  Stream<ConnectionStatus> build() => statuses;
}

class _Main extends MainOutboundsNotifier {
  _Main(this.groups);
  final Stream<OutboundGroupList> groups;
  @override
  Stream<OutboundGroupList> build() => groups;
}

class _Repo implements ProxyRepository {
  final requested = <String>[];
  @override
  TaskEither<ProxyFailure, Unit> urlTestProxies(List<String> tags) {
    requested.addAll(tags);
    return TaskEither.of(unit);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
