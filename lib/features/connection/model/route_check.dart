import 'dart:async';

import 'package:hiddify/core/model/constants.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';

/// MainOutboundsInfo lists the selected member of each group. A Trail profile
/// can have several layers (select -> lowest -> fallback -> actual server).
OutboundInfo? selectedServer(OutboundGroupList list) {
  final groups = {for (final group in list.items) group.tag: group};
  // Without a selector only an unambiguous root is safe to follow.
  final children = {for (final group in list.items) group.selected};
  var group = groups['select'] ?? list.items.where((item) => !children.contains(item.tag)).singleOrNull;
  final seen = <String>{};
  while (group != null && seen.add(group.tag)) {
    final tag = group.selected;
    final member = group.items.where((item) => item.tag == tag).firstOrNull;
    if (member == null || tag.isEmpty || member.resting) return null;
    if (!member.isGroup) {
      final type = member.type.split(' ').first;
      if (type == 'direct' ||
          type == 'block' ||
          const {'direct', 'bypass', 'direct-fragment'}.contains(tag.split(' §').first)) {
        return null;
      }
      return member;
    }
    group = groups[tag];
  }
  return null;
}

enum RouteResult { checking, working, failed, unconfirmed }

/// Independent evidence for the UI while the core has no verdict. The core's
/// lifecycle and its control commands continue to use the original status.
class RouteCheck {
  RouteCheck(this.request, this.report, {this.now = DateTime.now}) {
    _deadline = Timer(_limit, _expired);
  }

  final void Function(String tag) request;
  final void Function(RouteResult result) report;
  final DateTime Function() now;
  static const _limit = Duration(seconds: 15);
  late Timer _deadline;
  Timer? _refresh;
  String? _tag;
  late DateTime _since;
  DateTime? _lastTest;

  void update(OutboundInfo? server) {
    if (server?.tag != _tag) {
      _refresh?.cancel();
      _deadline.cancel();
      _tag = server?.tag;
      _lastTest = null;
      report(RouteResult.checking);
      _start();
      return;
    }
    if (server == null || !server.hasUrlTestTime() || server.urlTestDelay <= 0) return;
    final tested = server.urlTestTime.toDateTime();
    if (tested.isBefore(_since) || (_lastTest != null && !tested.isAfter(_lastTest!))) return;
    _lastTest = tested;
    _deadline.cancel();
    final live = ConnectionConst.isValidDelay(server.urlTestDelay);
    report(live ? RouteResult.working : RouteResult.failed);
    _schedule(live ? 30 : 10);
  }

  void _start() {
    _since = now();
    _deadline = Timer(_limit, _expired);
    if (_tag case final tag?) request(tag);
  }

  void _expired() {
    report(RouteResult.unconfirmed);
    if (_tag != null) _schedule(10);
  }

  void _schedule(int seconds) {
    _refresh?.cancel();
    _refresh = Timer(Duration(seconds: seconds), _start);
  }

  void dispose() {
    _deadline.cancel();
    _refresh?.cancel();
  }
}
