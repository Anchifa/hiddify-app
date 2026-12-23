import 'dart:async';

import 'package:hiddify/core/model/region.dart';
import 'package:hiddify/core/preferences/general_preferences.dart';
import 'package:hiddify/features/app_based_routing/data/auto_selection_repository.dart';
import 'package:hiddify/features/app_based_routing/data/auto_selection_repository_provider.dart';
import 'package:hiddify/features/app_based_routing/data/selected_data_provider.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_mode.dart';
import 'package:hiddify/features/app_based_routing/model/pkg_flag.dart';
import 'package:hiddify/features/app_based_routing/overview/auto_selection_notifier.dart';
import 'package:hiddify/features/settings/data/config_option_repository.dart';
import 'package:hiddify/utils/utils.dart';
import 'package:installed_apps/installed_apps.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'app_based_routing_notifier.g.dart';

Region appSelectionRegion(AppProxyMode mode, Region configured, Region? active) =>
    mode == AppProxyMode.exclude ? active ?? Region.ru : configured;

@riverpod
class AppBasedRouting extends _$AppBasedRouting with AppLogger {
  StreamSubscription? _includeSubscription;
  StreamSubscription? _excludeSubscription;
  Timer? _timer;

  /// Installed packages, listed once per build: auto selected patterns are matched against them.
  late Future<Set<String>> _phonePkgs;

  @override
  Future<void> build() async {
    ref.listen(ConfigOptions.region, (_, _) => _onRegionChanged());
    _phonePkgs = InstalledApps.getInstalledApps(
      excludeSystemApps: false,
      excludeNonLaunchableApps: false,
      detectPlatformType: false,
    ).then((apps) => apps.map((e) => e.packageName).toSet());
    final phonePkgs = await _phonePkgs;
    // apps installed since the list was applied
    await ref.read(appProxyDataSourceProvider).matchAutoPatterns(phonePkgs: phonePkgs);
    _includeSubscription = ref
        .read(appProxyDataSourceProvider)
        .watchActivePackages(phonePkgs: phonePkgs, mode: AppProxyMode.include)
        .listen((pkgs) => ref.read(Preferences.includeApps.notifier).update(pkgs));
    _excludeSubscription = ref
        .read(appProxyDataSourceProvider)
        .watchActivePackages(phonePkgs: phonePkgs, mode: AppProxyMode.exclude)
        .listen((pkgs) => ref.read(Preferences.excludeApps.notifier).update(pkgs));

    // Persist the rule and manual opt-outs, including packages currently uninstalled.
    final patternSubscription = ref
        .read(appProxyDataSourceProvider)
        .watchAll(mode: AppProxyMode.exclude)
        .map((rows) {
          if (!rows.any((row) => row.pkgName == 'ru.*' && PkgFlag.autoSelection.check(row.flags))) return '';
          return [
            'ru.*',
            for (final row in rows)
              if (row.pkgName.startsWith('ru.') && PkgFlag.forceDeselection.check(row.flags)) row.pkgName,
          ].join(';');
        })
        .distinct()
        .listen((rule) => ref.read(Preferences.russianBypassPattern.notifier).update(rule));
    ref.onDispose(patternSubscription.cancel);

    _timer = Timer.periodic(const Duration(days: 1), (_) async => await _autoSelectionUpdate());
    ref.onDispose(() {
      _includeSubscription?.cancel();
      _excludeSubscription?.cancel();
      _timer?.cancel();
    });
    await _autoSelectionUpdate();
  }

  AppProxyMode? get _mode => ref.read(Preferences.perAppProxyModeInUse);

  bool get _autoOn => ref.read(Preferences.autoAppsSelectionRegion) != null;

  Region _region(AppProxyMode mode) =>
      appSelectionRegion(mode, ref.read(ConfigOptions.region), ref.read(Preferences.autoAppsSelectionRegion));

  Future<void> setEnabled(bool enabled) async {
    await ref.read(Preferences.perAppProxyEnabled.notifier).update(enabled);
    if (enabled) await _autoSelectionUpdate();
  }

  Future<void> changeMode(AppProxyMode next) async {
    final current = ref.read(Preferences.perAppProxyMode);
    if (current == next) return;
    await ref.read(Preferences.perAppProxyMode.notifier).update(next);
    ref.read(autoSelectionIssueProvider.notifier).update(null);
    if (_autoOn) await _clearAutoSelection(current);
    await _autoSelectionUpdate();
  }

  Future<void> setAutoSelection(bool enabled) async {
    final mode = _mode;
    if (mode == null) return;
    await ref.read(Preferences.autoAppsSelectionOffByUser.notifier).update(!enabled);
    if (enabled) {
      await _loading(() => _applyAutoSelection(mode));
    } else {
      await _clearAutoSelection(mode);
      ref.read(autoSelectionIssueProvider.notifier).update(null);
    }
  }

  Future<void> updateAutoSelection() async {
    final mode = _mode;
    if (mode != null) await _loading(() => _applyAutoSelection(mode));
  }

  /// The new region's list isn't applied by itself: auto selection turns off, as with its switch.
  Future<void> _onRegionChanged() async {
    ref.read(autoSelectionIssueProvider.notifier).update(null);
    if (!_autoOn || ref.read(Preferences.perAppProxyMode) == AppProxyMode.exclude) return;
    // auto apps stay with their mode, also while App-based routing is off
    await _clearAutoSelection(ref.read(Preferences.perAppProxyMode));
  }

  Future<void> _autoSelectionUpdate() async {
    final mode = _mode;
    if (mode == null || ref.read(Preferences.autoAppsSelectionOffByUser)) return;
    if (!_autoOn) {
      if (mode != AppProxyMode.exclude) return;
      await _loading(() => _applyAutoSelection(mode));
      return;
    }
    final lastUpdate = ref.read(Preferences.autoAppsSelectionLastUpdate);
    if (lastUpdate != null && DateTime.now().difference(lastUpdate) < const Duration(days: 1)) return;
    await _loading(() => _applyAutoSelection(mode));
  }

  Future<void> _applyAutoSelection(AppProxyMode mode) async {
    loggy.info('Performing auto selection');
    final region = _region(mode);
    final russianBypass = mode == AppProxyMode.exclude && region == Region.ru;
    // Seed the pattern before the network request, including on an offline first launch.
    if (russianBypass && !_autoOn) {
      await _storeSelection(mode, region, const {'ru.*'});
      if (!ref.mounted || _mode != mode || !_autoOn) return;
    }
    final (list, result) = await ref.read(autoSelectionRepoProvider).getByAppProxyMode(mode: mode, region: region);
    // the region or the mode changed while the list loaded, and that change already settled auto selection
    if (!ref.mounted || _mode != mode || _region(mode) != region || ref.read(Preferences.autoAppsSelectionOffByUser)) {
      return;
    }
    if (result == AutoSelectionResult.success) {
      await _storeSelection(mode, region, russianBypass ? {'ru.*', ...list!} : list!);
      await ref.read(Preferences.autoAppsSelectionLastUpdate.notifier).update(DateTime.now());
    } else if (!russianBypass && result == AutoSelectionResult.notFound) {
      // this region has no list for this mode, so auto selection turns off
      await _clearAutoSelection(mode);
    }
    ref.read(autoSelectionIssueProvider.notifier).update(result);
  }

  Future<void> _storeSelection(AppProxyMode mode, Region region, Set<String> apps) async {
    final installed = await _phonePkgs;
    if (!ref.mounted || _mode != mode || ref.read(Preferences.autoAppsSelectionOffByUser)) return;
    final dataSource = ref.read(appProxyDataSourceProvider);
    await dataSource.applyAutoSelection(autoList: apps, mode: mode);
    await dataSource.matchAutoPatterns(phonePkgs: installed);
    if (ref.mounted && _mode == mode) await ref.read(Preferences.autoAppsSelectionRegion.notifier).update(region);
  }

  Future<void> _clearAutoSelection(AppProxyMode mode) async {
    loggy.info('Clearing auto selected');
    await ref.read(appProxyDataSourceProvider).clearAutoSelected(mode: mode);
    await ref.read(Preferences.autoAppsSelectionRegion.notifier).update(null);
  }

  Future<void> _loading(Future<void> Function() operation) =>
      ref.read(autoSelectionLoadingProvider.notifier).doAsync(operation);
}
