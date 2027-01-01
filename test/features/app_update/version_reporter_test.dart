import 'package:dio/dio.dart';
import 'package:fixnum/fixnum.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/features/app_update/version_reporter.dart';
import 'package:hiddify/features/profile/data/profile_parser.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/trail_traffic/traffic_ledger.dart';
import 'package:hiddify/features/trail_traffic/traffic_monitor.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _token = 'JFzbhAfA2Eon00FHXAslh6zRBbFNDdN2PY17Tej_3mo';
final _endpoint = Uri.parse('https://reports.example.invalid/v1/client-version');

ProfileEntity _remote(String? token) => ProfileEntity.remote(
  id: 'profile-id',
  active: true,
  name: 'Test subscription',
  url: 'https://example.invalid/profile',
  lastUpdate: DateTime.utc(2026, 12, 7),
  populatedHeaders: token == null ? null : {versionReportKeyHeader: token},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences preferences;
  late Dio client;
  late List<RequestOptions> requests;
  late DateTime now;
  late bool offline;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    requests = [];
    now = DateTime.utc(2026, 12, 7, 9);
    offline = false;
    client = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            if (offline) {
              handler.reject(DioException(requestOptions: options, type: DioExceptionType.connectionError));
            } else {
              handler.resolve(
                Response<void>(
                  requestOptions: options,
                  statusCode: 204,
                  headers: Headers.fromMap({
                    'x-trail-traffic': ['stored'],
                  }),
                ),
              );
            }
          },
        ),
      );
    addTearDown(() => client.close(force: true));
  });

  VersionReporter reporter([String version = '5.9.1503']) => VersionReporter(
    endpoint: _endpoint,
    client: client,
    preferences: preferences,
    appInfo: AppInfoEntity(
      name: 'Trail',
      version: version,
      buildNumber: '5091503',
      release: Release.general,
      operatingSystem: 'windows',
      operatingSystemVersion: 'test',
      environment: Environment.prod,
    ),
    clock: () => now,
  );

  test('an enabled profile uses only its reporting token and the build endpoint', () async {
    final agent = reporter();
    await agent.report(_remote(null));
    await agent.report(_remote('invalid'));
    await agent.report(
      ProfileEntity.local(
        id: 'local',
        active: true,
        name: 'local',
        lastUpdate: now,
        populatedHeaders: {versionReportKeyHeader: _token},
      ),
    );
    expect(requests, isEmpty);

    final headers = ProfileParser.populateHeaders(
      content: '//version-report-key: $_token\n{}',
    ).getOrElse((failure) => throw failure);
    expect(headers[versionReportKeyHeader], _token);
    expect(ProfileParser.profileOverride(populatedHeaders: headers, userOverride: null), isNot(contains(_token)));
    await agent.report(_remote(headers[versionReportKeyHeader] as String));

    final request = requests.single;
    expect(request.uri, _endpoint);
    expect(request.followRedirects, isFalse);
    expect(request.headers['Authorization'], 'Bearer $_token');
    expect((request.data as Map).keys, unorderedEquals(['installation_id', 'version', 'platform', 'observed_at']));
    expect((request.data as Map<String, Object?>)['observed_at'], now.toIso8601String());
    expect((request.data as Map<String, Object?>)['platform'], 'windows');
    expect((request.data as Map<String, Object?>)['installation_id'], matches(RegExp(r'^[a-f0-9-]{36}$')));
  });

  test('deduplicates triggers and reports an upgrade before the daily refresh', () async {
    final agent = reporter();
    await Future.wait([agent.report(_remote(_token)), agent.report(_remote(_token))]);
    final installation = (requests.single.data as Map<String, Object?>)['installation_id'];
    await reporter().report(_remote(_token));
    expect(requests, hasLength(1));

    final upgraded = reporter('5.9.1504');
    await upgraded.report(_remote(_token));
    expect(requests, hasLength(2));
    expect((requests.last.data as Map<String, Object?>)['version'], '5.9.1504');
    expect((requests.last.data as Map<String, Object?>)['installation_id'], installation);

    now = now.add(const Duration(days: 1));
    await upgraded.report(_remote(_token));
    expect(requests, hasLength(3));
    expect((requests.last.data as Map<String, Object?>)['observed_at'], now.toIso8601String());
  });

  test('keeps the original timestamp and ID when a failed send is retried after restart', () async {
    offline = true;
    final originalTime = now;
    await reporter().report(_remote(_token));
    expect(requests, hasLength(1));

    offline = false;
    now = now.add(const Duration(hours: 2));
    await reporter().report(_remote(_token));
    await reporter().report(_remote(_token));
    expect(requests, hasLength(2));
    expect((requests.last.data as Map<String, Object?>)['observed_at'], originalTime.toIso8601String());
    expect(
      (requests.last.data as Map<String, Object?>)['installation_id'],
      (requests.first.data as Map<String, Object?>)['installation_id'],
    );
  });

  test('a delayed delivery starts the daily interval at acknowledgement', () async {
    offline = true;
    expect(await reporter().report(_remote(_token)), isFalse);
    now = now.add(const Duration(days: 2));
    offline = false;
    expect(await reporter().report(_remote(_token)), isTrue);
    now = now.add(const Duration(hours: 23));
    await reporter().report(_remote(_token));
    expect(requests, hasLength(2));
    now = now.add(const Duration(hours: 1));
    await reporter().report(_remote(_token));
    expect(requests, hasLength(3));
  });

  testWidgets('tray retries at 1, 5 and 15 minute intervals without duplicate periodic attempts', (tester) async {
    var attempts = 0;
    final schedule = VersionReportSchedule(() async => ++attempts == 5, canRun: () => true);
    schedule.trigger();
    await tester.pump();
    for (final (index, minutes) in [1, 5, 15, 15].indexed) {
      await tester.pump(Duration(minutes: minutes) - const Duration(seconds: 1));
      expect(attempts, index + 1);
      await tester.pump(const Duration(seconds: 1));
      expect(attempts, index + 2);
    }
    schedule.dispose();
    await tester.pump(const Duration(hours: 1));
    expect(attempts, 5);
  });

  testWidgets('VPN up during an offline request queues one immediate retry', (tester) async {
    var attempts = 0;
    final schedule = VersionReportSchedule(() async {
      attempts++;
      await Future<void>.delayed(const Duration(seconds: 2));
      return attempts > 1;
    }, canRun: () => true);
    schedule.trigger();
    schedule.trigger();
    schedule.trigger();
    expect(attempts, 1);
    await tester.pump(const Duration(seconds: 2));
    expect(attempts, 2);
    await tester.pump(const Duration(minutes: 2));
    expect(attempts, 2);
    schedule.dispose();
  });

  testWidgets('VPN up cancels a pending retry and periodic checks continue in the tray', (tester) async {
    var attempts = 0;
    final schedule = VersionReportSchedule(() async => ++attempts > 1, canRun: () => true);
    schedule.trigger();
    await tester.pump();
    schedule.trigger();
    await tester.pump(const Duration(minutes: 1));
    expect(attempts, 2);
    await tester.pump(const Duration(minutes: 14));
    expect(attempts, 3);
    schedule.dispose();
  });

  test('traffic survives an offline disconnect, uses version identity and retries without secrets', () async {
    final agent = reporter();
    final profile = _remote(_token);
    await agent.report(profile);
    final ledger = TrafficLedger(preferences, agent.trafficScope(profile)!);
    var bytes = 100;
    final monitor = TrafficMonitor(
      agent,
      preferences,
      (name) async => OutboundGroupList(
        items: [
          OutboundGroup(
            items: [OutboundInfo(tag: 'private address', type: 'Hysteria2')..download = Int64(bytes)],
          ),
        ],
      ),
    );
    addTearDown(monitor.dispose);
    offline = true;
    monitor.profile(profile);
    monitor.connection(running: true, stopped: false);
    await monitor.checkpoint();
    bytes = 150;
    await monitor.beforeStop();
    monitor.connection(running: false, stopped: true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ledger.pending(DateTime.now()).single['hy'], [150, 0]);
    bytes = 200;
    offline = false;
    monitor.connection(running: true, stopped: false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final data = requests.last.data as Map;
    expect(data['installation_id'], (requests.first.data as Map)['installation_id']);
    expect((data['traffic'] as Map)['hy'], [350, 0]);
    expect(data.toString(), isNot(contains('private address')));
    expect(requests.last.followRedirects, isFalse);
    expect(ledger.pending(DateTime.now()), isEmpty);
    monitor.dispose();
  });

  test('allows just a fixed HTTPS endpoint without embedded credentials or query', () {
    expect(VersionReporter.parseEndpoint(_endpoint.toString()), _endpoint);
    for (final raw in [
      '',
      'http://example.invalid/v1/client-version',
      'https://example.invalid/else',
      'https://user@example.invalid/v1/client-version',
      'https://example.invalid/v1/client-version?q=1',
    ]) {
      expect(VersionReporter.parseEndpoint(raw), isNull);
    }
  });
}
