import 'package:hiddify/hiddifycore/generated/v2/hcore/hcore.pb.dart';

typedef Volume = ({int up, int down});

enum RouteKind {
  hysteria('Hysteria 2'),
  vless('VLESS'),
  awg('AWG'),
  direct('Напрямую'),
  other('Не определён');

  const RouteKind(this.label);
  final String label;

  bool get vpn => this == hysteria || this == vless || this == awg;

  static RouteKind parse(String type) => switch (type.split(' · ').first.trim().toLowerCase()) {
    'hysteria2' || 'hysteria 2' => hysteria,
    'vless' => vless,
    'awg' || 'amneziawg' => awg,
    'direct' => direct,
    _ => other,
  };
}

typedef ExitVolume = ({RouteKind kind, Volume bytes});

/// One local sample. Tags are only used for deduplication within this core response.
class TrafficSnapshot {
  TrafficSnapshot(SystemInfo info, OutboundGroupList groups)
    : total = (up: info.uplinkTotal.toInt(), down: info.downlinkTotal.toInt()) {
    final seen = <String>{};
    for (final group in groups.items) {
      for (final item in group.items) {
        if (item.isGroup || item.tag.isEmpty || !seen.add(item.tag)) continue;
        exits.add((kind: RouteKind.parse(item.type), bytes: (up: item.upload.toInt(), down: item.download.toInt())));
      }
    }
  }

  final Volume total;
  final exits = <ExitVolume>[];

  Volume _sum(Iterable<ExitVolume> items) {
    var up = 0;
    var down = 0;
    for (final item in items) {
      up += item.bytes.up;
      down += item.bytes.down;
    }
    return (up: up, down: down);
  }

  Volume? get vpn {
    final known = exits.where((e) => e.kind.vpn);
    if (known.isEmpty || (total.up + total.down > 0 && exits.every((e) => e.bytes.up + e.bytes.down == 0))) {
      return null;
    }
    return _sum(known);
  }

  // The core samples the two sources separately. Keep negative differences visible.
  Volume get difference {
    final listed = _sum(exits);
    return (up: total.up - listed.up, down: total.down - listed.down);
  }
}
