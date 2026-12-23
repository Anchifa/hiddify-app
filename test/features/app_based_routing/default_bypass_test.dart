import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/db/db.dart';
import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/app_based_routing/data/app_proxy_data_source.dart';
import 'package:hiddify/features/app_based_routing/data/auto_selection_repository.dart';
import 'package:hiddify/features/app_based_routing/data/auto_selection_repository_provider.dart';
import 'package:hiddify/features/app_based_routing/data/selected_data_provider.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_backup.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_mode.dart';
import 'package:hiddify/features/app_based_routing/overview/app_based_routing_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Lists implements AutoSelectionRepository {
  int calls = 0;
  @override
  Future<(Set<String>?, AutoSelectionResult)> getByAppProxyMode({
    required AppProxyMode mode,
    required Region region,
  }) async {
    expect(mode, AppProxyMode.exclude);
    expect(region, Region.ru);
    calls++;
    if (calls == 1) return (null, AutoSelectionResult.failure);
    return ({'ru.*', 'by.bank'}, AutoSelectionResult.success);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const installed = {'ru.a', 'ru.b', 'com.bank', 'by.bank', 'rux.other'};
  late ProviderContainer c;
  late Db db;
  late AppProxyDao dao;
  late _Lists lists;
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('installed_apps'),
      (_) async => [
        for (final pkg in installed) {'name': pkg, 'package_name': pkg},
      ],
    );
    SharedPreferences.setMockInitialValues({});
    db = Db(NativeDatabase.memory());
    dao = AppProxyDao(db);
    lists = _Lists();
    c = ProviderContainer(
      overrides: [
        appProxyDataSourceProvider.overrideWithValue(dao),
        autoSelectionRepoProvider.overrideWithValue(lists),
      ],
    );
    await c.read(sharedPreferencesProvider.future);
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<AppBasedRouting> start() async {
    c.listen(appBasedRoutingProvider, (_, _) {});
    await c.read(appBasedRoutingProvider.future);
    return c.read(appBasedRoutingProvider.notifier);
  }

  Future<Set<String>> active() async =>
      (await dao.watchActivePackages(phonePkgs: installed, mode: AppProxyMode.exclude).first).toSet();

  test('profile exclusions coexist with offline RU seed, refresh and opt-out', () async {
    final service = await start();
    expect(lists.calls, 0);
    await dao.importPkgs(
      backup: const PerAppProxyBackup(
        exclude: PerAppProxyBackupMode(selected: ['com.bank'], deselected: ['ru.b']),
      ),
    );
    await service.setEnabled(true);
    expect(c.read(ConfigOptions.region), Region.other);
    expect(c.read(Preferences.autoAppsSelectionRegion), Region.ru);
    expect(await active(), {'ru.a', 'com.bank'});
    await service.updateAutoSelection();
    expect(await active(), {'ru.a', 'com.bank', 'by.bank'});
    await service.setAutoSelection(false);
    await service.setEnabled(false);
    await service.setEnabled(true);
    expect(await active(), {'com.bank'});
    expect(lists.calls, 2);
  });

  test('background rule remembers unchecked apps across reinstall and stops on opt-out', () async {
    final service = await start();
    Future<void> waitForRule(String target) async {
      final ready = Completer<void>();
      final sub = c.listen(Preferences.russianBypassPattern, (_, value) {
        if (value == target && !ready.isCompleted) ready.complete();
      }, fireImmediately: true);
      try {
        await ready.future.timeout(const Duration(seconds: 3));
      } finally {
        sub.close();
      }
    }

    await service.setEnabled(true);
    await waitForRule('ru.*');
    await dao.importPkgs(
      backup: const PerAppProxyBackup(exclude: PerAppProxyBackupMode(deselected: ['ru.uninstalled', 'com.other'])),
    );
    await waitForRule('ru.*;ru.uninstalled');
    await service.setAutoSelection(false);
    await waitForRule('');
  });

  test('existing bypass mode starts RU selection and proxy-only stays separate', () async {
    await c.read(Preferences.perAppProxyEnabled.notifier).update(true);
    final service = await start();
    expect(await active(), {'ru.a', 'ru.b'});
    await service.changeMode(AppProxyMode.include);
    expect(c.read(Preferences.autoAppsSelectionRegion), isNull);
    expect(lists.calls, 1);
    await service.changeMode(AppProxyMode.exclude);
    expect(await active(), {'ru.a', 'ru.b', 'by.bank'});
  });
}
