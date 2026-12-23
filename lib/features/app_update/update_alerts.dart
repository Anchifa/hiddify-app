import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hiddify/core/http_client/dio_http_client.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/features/app_update/data/app_update_repository.dart';
import 'package:hiddify/features/app_update/model/remote_version_entity.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:version/version.dart';
import 'package:workmanager/workmanager.dart';

const _job = 'trail.release.check';
const _id = 67324;
const _later = 'later';
const _open = 'update';
const _frequency = Duration(hours: 6);
const _settings = InitializationSettings(
  android: AndroidInitializationSettings('ic_stat_logo'),
  windows: WindowsInitializationSettings(
    appName: 'Trail',
    appUserModelId: 'OneDash.Trail',
    guid: '681c2de6-0549-476e-ae18-918ab085a115',
  ),
);

class ReleaseReminder {
  ReleaseReminder(this.prefs, this.installed, {DateTime Function()? clock}) : now = clock ?? DateTime.now;
  final SharedPreferences prefs;
  final String installed;
  final DateTime Function() now;
  static const _last = 'trail_release_checked';
  static const _version = 'trail_release_offered';
  static const _next = 'trail_release_reminder';
  int get _time => now().millisecondsSinceEpoch;
  bool get due {
    final elapsed = _time - (prefs.getInt(_last) ?? 0);
    return elapsed < 0 || elapsed >= _frequency.inMilliseconds;
  }

  Future<void> checked() => prefs.setInt(_last, _time);
  bool eligible(String version, {bool tapped = false}) {
    if (Version.parse(version) <= Version.parse(installed) || version == prefs.getString('ignored_release_version')) {
      return false;
    }
    return tapped || version != prefs.getString(_version) || _time >= (prefs.getInt(_next) ?? 0);
  }

  Future<void> offered(String version) async {
    await checked();
    await prefs.setString(_version, version);
    await prefs.setInt(_next, _time + const Duration(days: 3).inMilliseconds);
  }

  Future<void> later(String version) async {
    if (prefs.getString(_version) != version) return;
    await prefs.setInt(_next, _time + const Duration(days: 1).inMilliseconds);
  }
}

String updateSummary(String? changelog) {
  final line = (changelog ?? '')
      .split('\n')
      .map(
        (s) => s
            .replaceAll(RegExp(r'^\s*[-#>•]+\s*'), '')
            .replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m[1]!)
            .replaceAll(RegExp('[*_`]'), '')
            .trim(),
      )
      .firstWhere((s) => s.isNotEmpty, orElse: () => 'Нажмите, чтобы посмотреть изменения и обновить Trail.');
  return line.runes.length > 135 ? '${String.fromCharCodes(line.runes.take(134))}…' : line;
}

String? _versionOf(NotificationResponse response) {
  final parts = response.payload?.split(':');
  if (parts == null || parts.length != 2 || !{_open, _later}.contains(parts.first)) return null;
  return RegExp(r'^\d+\.\d+\.\d+$').hasMatch(parts.last) ? parts.last : null;
}

@pragma('vm:entry-point')
Future<void> trailNotificationBackground(NotificationResponse response) async {
  final version = _versionOf(response);
  if (version == null || response.actionId != _later) return;
  final prefs = await SharedPreferences.getInstance();
  await ReleaseReminder(prefs, '0.0.0').later(version);
}

@pragma('vm:entry-point')
void trailUpdateWorker() {
  Workmanager().executeTask((task, _) async {
    if (task != _job || !Release.read().allowCustomUpdateChecker) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (prefs.getBool('intro_completed') != true) return true;
      final version = (await PackageInfo.fromPlatform()).version;
      final alerts = UpdateAlerts(
        ReleaseReminder(prefs, version),
        AppUpdateRepositoryImpl(
          httpClient: DioHttpClient(timeout: const Duration(seconds: 15), userAgent: 'Trail/$version', debug: false),
        ),
      );

      try {
        await alerts.start();
        await alerts.check(periodic: true);
        return true;
      } finally {
        alerts.dispose();
      }
    } catch (error) {
      debugPrint('Trail background update check: ${error.runtimeType}');
      return false;
    }
  });
}

class UpdateAlerts {
  UpdateAlerts(this.reminder, this.repository);
  final ReleaseReminder reminder;
  final AppUpdateRepository repository;
  final plugin = FlutterLocalNotificationsPlugin();
  Timer? _timer;
  bool _disposed = false;
  bool _ready = false;

  Future<void> _initialize({Future<void> Function()? open}) async {
    Future<void> respond(NotificationResponse response) async {
      final version = _versionOf(response);
      if (_disposed || version == null) return;
      if (response.actionId == _later || response.payload == '$_later:$version') {
        await reminder.later(version);
      } else {
        await open?.call();
      }
    }

    _ready =
        await plugin.initialize(
          settings: _settings,
          onDidReceiveNotificationResponse: respond,
          onDidReceiveBackgroundNotificationResponse: trailNotificationBackground,
        ) ==
        true;
    // Windows delivers cold starts to the callback too. Reading launch details
    // again there would open two dialogs for a single activation.
    if (open == null || _disposed || !Platform.isAndroid) return;
    final launch = await plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true && launch?.notificationResponse != null) {
      await respond(launch!.notificationResponse!);
    }
  }

  /// A worker only needs the notification plugin. The UI owns the polling schedule.
  Future<void> start({Future<void> Function()? open, void Function()? poll}) async {
    if (poll == null) {
      await _initialize();
      return;
    }
    try {
      await _initialize(open: open);
      if (_disposed) return;
      if (Platform.isWindows) {
        _timer = Timer.periodic(_frequency, (_) => poll());
      } else if (Platform.isAndroid) {
        await Workmanager().initialize(trailUpdateWorker);
        await Workmanager().registerPeriodicTask(
          _job,
          _job,
          frequency: _frequency,
          initialDelay: _frequency,
          existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
          constraints: Constraints(networkType: NetworkType.connected),
        );
      }
    } catch (error) {
      debugPrint('Trail update notifications: ${error.runtimeType}');
    }
  }

  /// A tap only requests a fresh check. Never trust a download URL from a notification.
  Future<RemoteVersionEntity?> check({bool tapped = false, bool foreground = false, bool periodic = false}) async {
    final prefs = reminder.prefs;
    if (Platform.isAndroid) await prefs.reload();
    if (_disposed || (!tapped && !periodic && !reminder.due)) return null;
    final result = await repository.getLatestVersion(includePreReleases: prefs.getBool('beta_updates') ?? false).run();
    final remote = result.fold((error) => throw error, (release) => release);
    if (_disposed) return null;
    if (!reminder.eligible(remote.version, tapped: tapped)) {
      await reminder.checked();
      return null;
    }
    if (tapped || foreground) {
      await reminder.offered(remote.version);
      return remote;
    }
    if (!_ready) return null;
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android != null && await android.areNotificationsEnabled() != true) return null;
    final payload = '$_open:${remote.version}';
    await plugin.show(
      id: _id,
      title: 'Доступно обновление Trail ${remote.version}',
      body: updateSummary(remote.changelog),
      payload: payload,
      notificationDetails: releaseNotificationDetails(remote.version),
    );
    await reminder.offered(remote.version);
    return null;
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}

NotificationDetails releaseNotificationDetails(String version) => NotificationDetails(
  android: const AndroidNotificationDetails(
    'trail_updates',
    'Обновления Trail',
    importance: Importance.high,
    priority: Priority.high,
    actions: [
      AndroidNotificationAction(_open, 'Обновить', showsUserInterface: true),
      AndroidNotificationAction(_later, 'Напомнить позже'),
    ],
  ),
  windows: WindowsNotificationDetails(
    actions: [
      WindowsAction(content: 'Обновить', arguments: '$_open:$version'),
      WindowsAction(content: 'Напомнить позже', arguments: '$_later:$version'),
    ],
  ),
);
