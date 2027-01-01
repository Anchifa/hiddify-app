import 'dart:async';

import 'package:grpc/grpc.dart' show CallOptions;
import 'package:hiddify/features/app_update/version_reporter.dart';
import 'package:hiddify/features/profile/model/profile_entity.dart';
import 'package:hiddify/features/trail_traffic/traffic_ledger.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcommon/common.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore_service.pbgrpc.dart';
import 'package:hiddify/utils/custom_loggers.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<OutboundGroupList?> readTraffic(CoreClient client, String profile) async {
  final opt = CallOptions(timeout: const Duration(seconds: 3));
  final (info, groups) = await (
    client.getSystemInfo(Empty(), options: opt),
    client.outboundsInfo(Empty(), options: opt).first,
  ).wait;
  if (info.currentProfile != profile) return null;
  return groups;
}

class TrafficMonitor with AppLogger {
  TrafficMonitor(this.reporter, this.prefs, this.read) {
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => tick());
  }

  final VersionReporter reporter;
  final SharedPreferences prefs;
  final Future<OutboundGroupList?> Function(String) read;
  late final Timer _timer;
  ProfileEntity? _profile;
  String? _scope;
  bool _running = false;
  bool _disposed = false;
  bool _fresh = false;
  bool _baseline = false;
  int _epoch = 0;
  Future<void>? _sampling;
  final _sending = <String>{};
  final _next = <String, DateTime>{};

  void profile(ProfileEntity? value) {
    final scope = reporter.trafficScope(value);
    if (scope == _scope && value?.id == _profile?.id) {
      _profile = value;
      return;
    }
    if (_profile != null) {
      _baseline = true;
      _fresh = false;
      _epoch++;
    }
    _scope = scope;
    _profile = value;
    tick(force: true);
  }

  void newSession() {
    _fresh = true;
    _baseline = false;
    _epoch++;
  }

  void connection({required bool running, required bool stopped}) {
    if (stopped && _running) newSession();
    if (!running && !stopped) return;
    if (running == _running && !stopped) return;
    _running = running;
    if (running || stopped) tick(force: true);
  }

  void tick({bool force = false}) {
    if (_disposed || _scope == null) return;
    unawaited(_tick(force));
  }

  Future<void> _tick(bool force) async {
    if (_running) await checkpoint();
    final scope = _scope;
    final profile = _profile;
    if (_disposed || scope == null || profile == null || _sending.contains(scope)) return;
    final now = DateTime.now().toUtc();
    if (!force && (_next[scope]?.isAfter(now) ?? false)) return;
    _sending.add(scope);
    try {
      final ledger = TrafficLedger(prefs, scope);
      final batch = ledger.pending(now);
      for (final payload in batch.take(4)) {
        if (_disposed || scope != _scope) return;
        if (!await reporter.sendTraffic(profile, payload)) {
          _next[scope] = now.add(const Duration(minutes: 2));
          return;
        }
        await ledger.acknowledge(payload);
      }
      if (batch.isNotEmpty) _next[scope] = now.add(Duration(minutes: batch.length > 4 ? 1 : 15));
    } catch (e) {
      loggy.warning('Traffic sync failed (${e.runtimeType})');
    } finally {
      _sending.remove(scope);
    }
  }

  Future<void> checkpoint() => _sampling ??= _sample().whenComplete(() => _sampling = null);

  Future<void> beforeStop() async {
    await checkpoint().timeout(const Duration(milliseconds: 900), onTimeout: () {});
  }

  Future<void> _sample() async {
    final scope = _scope;
    final profile = _profile;
    final epoch = _epoch;
    if (_disposed || !_running || scope == null || profile == null) return;
    try {
      final groups = await read(profile.name);
      if (groups == null || groups.items.isEmpty || epoch != _epoch || _disposed || scope != _scope) return;
      await TrafficLedger(prefs, scope).record(groups, DateTime.now(), fresh: _fresh, baseline: _baseline);
      if (epoch == _epoch) {
        _fresh = false;
        _baseline = false;
      }
    } catch (e) {
      loggy.debug('Traffic sample unavailable (${e.runtimeType})');
    }
  }

  void dispose() {
    _disposed = true;
    _timer.cancel();
  }
}
