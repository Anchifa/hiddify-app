import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/features/app_update/data/app_update_repository.dart';
import 'package:hiddify/features/app_update/model/app_update_failure.dart';
import 'package:hiddify/features/app_update/model/remote_version_entity.dart';
import 'package:hiddify/features/app_update/update_alerts.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Repo implements AppUpdateRepository {
  int calls = 0;
  bool beta = false;
  @override
  TaskEither<AppUpdateFailure, RemoteVersionEntity> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  }) => TaskEither(() async {
    calls++;
    beta = includePreReleases;
    return right(
      RemoteVersionEntity(
        version: '6.0.2',
        buildNumber: '6000004',
        releaseTag: 'v6.0.2',
        preRelease: false,
        url: 'https://example.invalid/',
        publishedAt: DateTime.utc(2026),
        flavor: Environment.prod,
      ),
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DateTime time;
  late SharedPreferences prefs;
  late ReleaseReminder reminder;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    time = DateTime.utc(2026, 12, 23);
    reminder = ReleaseReminder(prefs, '6.0.1', clock: () => time);
  });

  test('startup, six-hour checks and tap use the selected channel', () async {
    final repo = _Repo();
    final alerts = UpdateAlerts(reminder, repo);
    addTearDown(alerts.dispose);
    await prefs.setBool('beta_updates', true);
    expect((await alerts.check(foreground: true))?.version, '6.0.2');
    expect(repo.beta, isTrue);
    time = time.add(const Duration(hours: 5, minutes: 59));
    expect(await alerts.check(), isNull);
    expect(repo.calls, 1);
    time = time.add(const Duration(minutes: 1));
    expect(await alerts.check(), isNull);
    expect(repo.calls, 2);
    expect((await alerts.check(tapped: true))?.version, '6.0.2');
  });

  test('dismissal waits three days across restarts but a newer release is independent', () async {
    await reminder.offered('6.0.2');
    final restarted = ReleaseReminder(prefs, '6.0.1', clock: () => time);
    time = time.add(const Duration(hours: 71));
    expect(restarted.eligible('6.0.2'), isFalse);
    expect(restarted.eligible('6.0.3'), isTrue);
    time = time.add(const Duration(hours: 1));
    expect(restarted.eligible('6.0.2'), isTrue);
  });

  test('later counts 24 hours from the action and stale actions do not overwrite it', () async {
    await reminder.offered('6.0.2');
    time = time.add(const Duration(hours: 2));
    await reminder.later('6.0.2');
    time = time.add(const Duration(hours: 23));
    await reminder.later('6.0.1');
    expect(reminder.eligible('6.0.2'), isFalse);
    time = time.add(const Duration(hours: 1));
    expect(reminder.eligible('6.0.2'), isTrue);
  });

  test('never offer installed, older or explicitly ignored releases', () async {
    await prefs.setString('ignored_release_version', '6.0.2');
    for (final v in ['5.9.1504', '6.0.1', '6.0.2']) {
      expect(reminder.eligible(v, tapped: true), isFalse);
    }
  });

  test('open and later on both platforms, background snooze on Android', () {
    final details = releaseNotificationDetails('6.0.2');
    expect(details.windows!.actions.map((a) => a.arguments), ['update:6.0.2', 'later:6.0.2']);
    expect(details.android!.actions!.map((a) => a.id), ['update', 'later']);
    expect(details.android!.actions!.map((a) => a.showsUserInterface), [true, false]);
    expect(details.windows!.actions.last.content, 'Напомнить позже');
  });

  testWidgets('background check posts once and denied notifications leave the foreground prompt available', (
    tester,
  ) async {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var allowed = false;
    final posted = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'initialize':
          return true;
        case 'areNotificationsEnabled':
          return allowed;
        case 'show':
          posted.add(call.arguments as Map<Object?, Object?>);
          return null;
        default:
          throw MissingPluginException(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final alerts = UpdateAlerts(reminder, _Repo());
    addTearDown(alerts.dispose);
    await alerts.start();
    await alerts.check(periodic: true);
    expect(posted, isEmpty);
    expect(reminder.due, isTrue);
    allowed = true;
    await alerts.check(periodic: true);
    await alerts.check(periodic: true);
    expect(posted.single['payload'], 'update:6.0.2');
    expect(posted.single['title'], contains('6.0.2'));
  });

  test('short plain text summary from release notes', () {
    expect(updateSummary('- **Исправили** [обновление](https://example.invalid)\n- Ещё'), 'Исправили обновление');
    expect(updateSummary(null), contains('обновить Trail'));
    expect(updateSummary('😀' * 180).runes.length, 135);
  });
}
