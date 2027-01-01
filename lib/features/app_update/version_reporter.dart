import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/profile/data/profile_parser.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

final versionReporterProvider = Provider<VersionReporter?>((ref) {
  final endpoint = VersionReporter.parseEndpoint(const String.fromEnvironment('trail_version_report_url'));
  if (endpoint == null) return null;
  final appInfo = ref.watch(appInfoProvider).requireValue;
  if (appInfo.environment != Environment.prod ||
      !appInfo.release.allowCustomUpdateChecker ||
      !const ['android', 'windows'].contains(appInfo.operatingSystem)) {
    return null;
  }

  const timeout = Duration(seconds: 8);
  final client = Dio(BaseOptions(connectTimeout: timeout, sendTimeout: timeout, receiveTimeout: timeout));
  ref.onDispose(() => client.close(force: true));
  return VersionReporter(
    endpoint: endpoint,
    client: client,
    preferences: ref.watch(sharedPreferencesProvider).requireValue,
    appInfo: appInfo,
  );
});

typedef _Observation = ({String version, DateTime observedAt, DateTime? deliveredAt});

class VersionReporter with AppLogger {
  VersionReporter({
    required Uri endpoint,
    required Dio client,
    required SharedPreferences preferences,
    required AppInfoEntity appInfo,
    DateTime Function()? clock,
  }) : _endpoint = endpoint,
       _client = client,
       _preferences = preferences,
       _appInfo = appInfo,
       _clock = clock ?? DateTime.now;

  static const _installationKey = 'trail_version_report_installation';
  static final _tokens = RegExp(r'^[A-Za-z0-9_-]{32,128}$');
  static const _interval = Duration(days: 1);

  final Uri _endpoint;
  final Dio _client;
  final SharedPreferences _preferences;
  final AppInfoEntity _appInfo;
  final DateTime Function() _clock;
  final _inFlight = <String>{};

  String? _reportToken(ProfileEntity? profile) {
    if (profile is! RemoteProfileEntity) return null;
    final token = profile.populatedHeaders?[versionReportKeyHeader];
    return token is String && _tokens.stringMatch(token) == token ? token : null;
  }

  String? trafficScope(ProfileEntity? profile) {
    final token = _reportToken(profile);
    return token == null ? null : sha256.convert(utf8.encode('$_endpoint\n$token')).toString();
  }

  Future<bool> sendTraffic(ProfileEntity profile, Map<String, Object> totals) async {
    final token = _reportToken(profile);
    if (token == null) return false;
    try {
      final installation = _preferences.getString(_installationKey) ?? const Uuid().v4();
      if (!await _preferences.setString(_installationKey, installation)) return false;
      final response = await _client.postUri<void>(
        _endpoint,
        data: {
          'installation_id': installation,
          'version': _appInfo.version,
          'platform': _appInfo.operatingSystem,
          'observed_at': _clock().toUtc().toIso8601String(),
          'traffic': totals,
        },
        options: Options(
          contentType: Headers.jsonContentType,
          headers: {'Authorization': 'Bearer $token'},
          followRedirects: false,
        ),
      );
      return response.statusCode == 204 && response.headers.value('x-trail-traffic') == 'stored';
    } catch (error) {
      loggy.debug('traffic delivery failed (${error.runtimeType})');
      return false;
    }
  }

  static Uri? parseEndpoint(String configured) {
    final uri = Uri.tryParse(configured);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.path != '/v1/client-version') {
      return null;
    }
    return uri;
  }

  /// Returns false when delivery should be retried.
  Future<bool> report(ProfileEntity? profile) async {
    final token = _reportToken(profile);
    if (token == null) return true;
    final scope = sha256.convert(utf8.encode('$_endpoint\n$token'));
    final key = 'trail_version_report_$scope';
    if (!_inFlight.add(key)) return true;

    try {
      final now = _clock().toUtc();
      final previous = _readObservation(key);
      final currentVersion = _appInfo.version;
      final _Observation observation;
      if (previous == null || previous.version != currentVersion || previous.observedAt.isAfter(now)) {
        observation = (version: currentVersion, observedAt: now, deliveredAt: null);
      } else if (previous.deliveredAt case final deliveredAt?) {
        if (!deliveredAt.isAfter(now) && now.difference(deliveredAt) < _interval) return true;
        observation = (version: currentVersion, observedAt: now, deliveredAt: null);
      } else {
        observation = previous;
      }

      final installation = _preferences.getString(_installationKey) ?? const Uuid().v4();
      if (!await _preferences.setString(_installationKey, installation) || !await _saveObservation(key, observation)) {
        return false;
      }

      final response = await _client.postUri<void>(
        _endpoint,
        data: {
          'installation_id': installation,
          'version': observation.version,
          'platform': _appInfo.operatingSystem,
          'observed_at': observation.observedAt.toIso8601String(),
        },
        options: Options(
          contentType: Headers.jsonContentType,
          headers: {'Authorization': 'Bearer $token'},
          followRedirects: false,
        ),
      );
      if (response.statusCode == 204) {
        await _saveObservation(key, (
          version: currentVersion,
          observedAt: observation.observedAt,
          deliveredAt: _clock().toUtc(),
        ));
        return true;
      }
    } on DioException catch (error) {
      // The exception contains request headers. Log only the failure category.
      final category = error.type.name;
      loggy.debug('version report delivery failed ($category)');
    } catch (error) {
      final type = error.runtimeType;
      loggy.warning('could not record the app version ($type)');
    } finally {
      _inFlight.remove(key);
    }
    return false;
  }

  _Observation? _readObservation(String key) {
    final value = _preferences.getString(key);
    if (value == null) return null;
    try {
      final data = jsonDecode(value);
      if (data case {
        'version': final String version,
        'observed_at': final String date,
        'delivered': final bool delivered,
      }) {
        if (DateTime.tryParse(date) case final observedAt?) {
          return (
            version: version,
            observedAt: observedAt,
            deliveredAt: delivered ? DateTime.tryParse(data['delivered_at']?.toString() ?? '') ?? observedAt : null,
          );
        }
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<bool> _saveObservation(String key, _Observation observation) => _preferences.setString(
    key,
    jsonEncode({
      'version': observation.version,
      'observed_at': observation.observedAt.toIso8601String(),
      'delivered': observation.deliveredAt != null,
      if (observation.deliveredAt case final time?) 'delivered_at': time.toIso8601String(),
    }),
  );
}

/// One schedule for the current profile. Always reread it before sending.
class VersionReportSchedule {
  VersionReportSchedule(this._send, {required this.canRun}) {
    _periodic = Timer.periodic(const Duration(minutes: 15), (_) {
      if (_retry == null && !_running && canRun()) trigger();
    });
  }

  final Future<bool> Function() _send;
  final bool Function() canRun;
  late final Timer _periodic;
  Timer? _retry;
  int _failures = 0;
  bool _running = false;
  bool _queued = false;
  bool _disposed = false;

  void trigger() {
    if (_disposed) return;
    if (_running) {
      // A VPN connection or profile change can arrive during an offline request.
      _queued = true;
      return;
    }
    _retry?.cancel();
    _retry = null;
    unawaited(_run());
  }

  Future<void> _run() async {
    _running = true;
    try {
      final done = await _send();
      if (_disposed) return;
      if (done) _failures = 0;
      if (!done && !_queued) {
        final minutes = switch (++_failures) {
          1 => 1,
          2 => 5,
          _ => 15,
        };
        _retry = Timer(Duration(minutes: minutes), () {
          _retry = null;
          if (canRun()) trigger();
        });
      }
    } finally {
      _running = false;
      if (_queued) {
        _queued = false;
        trigger();
      }
    }
  }

  void dispose() {
    _disposed = true;
    _periodic.cancel();
    _retry?.cancel();
  }
}
