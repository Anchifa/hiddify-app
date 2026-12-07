import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:hiddify/core/app_info/app_info_provider.dart';
import 'package:hiddify/core/model/app_info_entity.dart';
import 'package:hiddify/core/model/environment.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/app_update/data/app_update_data_providers.dart';
import 'package:hiddify/features/app_update/data/app_update_repository.dart';
import 'package:hiddify/features/app_update/model/app_update_failure.dart';
import 'package:hiddify/features/app_update/model/remote_version_entity.dart';
import 'package:hiddify/features/app_update/notifier/app_update_notifier.dart';
import 'package:hiddify/features/app_update/notifier/app_update_state.dart';
import 'package:hiddify/features/profile/data/profile_parser.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:version/version.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late _ReleaseRepository releases;
  late AppUpdateNotifier updater;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'last_update_check': DateTime.now().millisecondsSinceEpoch,
      'ignored_release_version': '5.9.1504',
    });
    releases = _ReleaseRepository();
    container = ProviderContainer(
      overrides: [
        appInfoProvider.overrideWith(_InstalledApp.new),
        appUpdateRepositoryProvider.overrideWithValue(releases),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sharedPreferencesProvider.future);
    await container.read(appInfoProvider.future);
    updater = container.read(appUpdateNotifierProvider.notifier);
  });

  test('reads the highest valid remote subscription minimum above the installed version', () {
    final old = _subscription('5.9.1502');
    final invalid = _subscription('v5.9.9999');
    final local = ProfileEntity.local(
      id: 'local',
      active: false,
      name: 'local',
      lastUpdate: DateTime(2026),
      populatedHeaders: {minAppVersionHeader: '5.9.9999'},
    );

    expect(updater.requiredSubscriptionVersion([old, invalid, local]), isNull);
    expect(
      updater.requiredSubscriptionVersion([old, invalid, local, _subscription('5.9.1504'), _subscription('5.9.1503')]),
      Version(5, 9, 1504),
    );
  });

  test('offers an ignored qualifying release even during the daily cooldown', () async {
    expect(await updater.checkOnStart(), isNull);
    expect(releases.checks, 0);
    expect(await updater.check(), isA<AppUpdateStateIgnored>());
    expect(await updater.checkSubscriptionMinimum(Version(5, 9, 1504)), releases.latest);
    expect(await updater.checkSubscriptionMinimum(Version(5, 9, 1505)), isNull);
    expect(await updater.checkOnStart(), isNull);
    expect(releases.checks, 3);
  });
}

ProfileEntity _subscription(String version) => ProfileEntity.remote(
  id: version,
  active: false,
  name: 'test',
  url: 'https://example.invalid/subscription',
  lastUpdate: DateTime(2026),
  populatedHeaders: ProfileParser.populateHeaders(
    content: '//min-app-version: $version\n{}',
  ).getOrElse((failure) => throw failure),
);

class _InstalledApp extends AppInfo {
  @override
  Future<AppInfoEntity> build() async => const AppInfoEntity(
    name: 'OneDash',
    version: '5.9.1502',
    buildNumber: '5901502',
    release: Release.general,
    operatingSystem: 'test',
    operatingSystemVersion: 'test',
    environment: Environment.prod,
  );
}

class _ReleaseRepository implements AppUpdateRepository {
  int checks = 0;
  final latest = RemoteVersionEntity(
    version: '5.9.1504',
    buildNumber: '5901504',
    releaseTag: 'v5.9.1504',
    preRelease: false,
    url: 'https://example.invalid/releases/v5.9.1504',
    publishedAt: DateTime(2026),
    flavor: Environment.prod,
  );

  @override
  TaskEither<AppUpdateFailure, RemoteVersionEntity> getLatestVersion({
    bool includePreReleases = false,
    Release release = Release.general,
  }) => TaskEither(() async {
    checks++;
    return right(latest);
  });
}
