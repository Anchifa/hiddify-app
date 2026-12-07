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

typedef _Observation = ({String version, DateTime observedAt, bool delivered});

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

  Future<void> report(ProfileEntity? profile) async {
    if (profile is! RemoteProfileEntity) return;
    final token = profile.populatedHeaders?[versionReportKeyHeader];
    if (token is! String || _tokens.stringMatch(token) != token) return;
    final scope = sha256.convert(utf8.encode('$_endpoint\n$token'));
    final key = 'trail_version_report_$scope';
    if (!_inFlight.add(key)) return;

    try {
      final now = _clock().toUtc();
      final previous = _readObservation(key);
      final currentVersion = _appInfo.version;
      final _Observation observation;
      if (previous == null || previous.version != currentVersion || previous.observedAt.isAfter(now)) {
        observation = (version: currentVersion, observedAt: now, delivered: false);
      } else if (previous.delivered) {
        if (now.difference(previous.observedAt) < _interval) return;
        observation = (version: currentVersion, observedAt: now, delivered: false);
      } else {
        observation = previous;
      }

      final installation = _preferences.getString(_installationKey) ?? const Uuid().v4();
      if (!await _preferences.setString(_installationKey, installation) || !await _saveObservation(key, observation)) {
        return;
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
        await _saveObservation(key, (version: currentVersion, observedAt: observation.observedAt, delivered: true));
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
  }

  _Observation? _readObservation(String key) {
    final value = _preferences.getString(key);
    if (value == null) return null;
    try {
      if (jsonDecode(value) case {
        'version': final String version,
        'observed_at': final String date,
        'delivered': final bool delivered,
      }) {
        if (DateTime.tryParse(date) case final observedAt?) {
          return (version: version, observedAt: observedAt, delivered: delivered);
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
      'delivered': observation.delivered,
    }),
  );
}
