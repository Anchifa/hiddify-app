import 'package:grpc/grpc.dart' show CallOptions;
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/app_update/version_reporter.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/trail_traffic/traffic_ledger.dart';
import 'package:hiddify/features/trail_traffic/traffic_snapshot.dart';
import 'package:hiddify/hiddifycore/generated/v2/hcommon/common.pb.dart';
import 'package:hiddify/hiddifycore/hiddify_core_service_provider.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

class TrailTrafficTile extends ConsumerWidget {
  const TrailTrafficTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
    leading: const Icon(Icons.swap_vert_rounded),
    title: const Text('Трафик Trail Pilot'),
    subtitle: const Text('Текущий сеанс и сохранённый объём VPN за сегодня'),
    onTap: () {
      final service = ref.read(hiddifyCoreServiceProvider);
      final scope = ref.read(versionReporterProvider)?.trafficScope(ref.read(activeProfileProvider).value);
      final ledger = scope == null ? null : TrafficLedger(ref.read(sharedPreferencesProvider).requireValue, scope);
      showDialog<void>(
        context: context,
        builder: (_) => TrafficDialog(
          ledger: ledger,
          read: () async {
            final client = service.core.bgClient;
            final options = CallOptions(timeout: const Duration(seconds: 4));
            final (info, groups) = await (
              client.getSystemInfo(Empty(), options: options),
              client.outboundsInfo(Empty(), options: options).first,
            ).wait;
            return TrafficSnapshot(info, groups);
          },
        ),
      );
    },
  );
}

class TrafficDialog extends StatefulWidget {
  const TrafficDialog({required this.read, this.ledger, super.key});
  final TrafficLedger? ledger;
  final Future<TrafficSnapshot> Function() read;

  @override
  State<TrafficDialog> createState() => _TrafficDialogState();
}

class _TrafficDialogState extends State<TrafficDialog> {
  late Future<TrafficSnapshot> sample = widget.read();

  void _refresh() {
    final next = widget.read();
    setState(() {
      sample = next;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<TrafficSnapshot>(
    future: sample,
    builder: (context, result) {
      final loading = result.connectionState != ConnectionState.done;
      return AlertDialog(
        title: const Text('Трафик Trail Pilot'),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: loading ? const LinearProgressIndicator() : _details(context, result.data),
        ),
        actions: [
          TextButton(onPressed: loading ? null : _refresh, child: const Text('Обновить')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть')),
        ],
      );
    },
  );

  Widget _details(BuildContext context, TrafficSnapshot? data) {
    String bytes(int n) => n.toString().replaceAllMapped(RegExp(r'\d(?=(\d{3})+$)'), (m) => '${m[0]} ');
    Widget line(String title, Volume? volume) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          Text(volume == null ? 'Нет данных' : '↓ ${bytes(volume.down)} Б   ↑ ${bytes(volume.up)} Б'),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.ledger?.today(DateTime.now()) case final today?) ...[
          line('Сохранено за сегодня · МСК', today.bytes),
          if (today.pending)
            const Text('Ожидает отправки')
          else if (today.bytes.up + today.bytes.down > 0)
            const Text('Сервер подтвердил суточный итог'),
          const Divider(),
        ],
        if (data == null)
          const Text('Счётчики сеанса недоступны. Проверьте подключение Trail и обновите данные.')
        else ...[
          line('За сеанс через Trail', data.total),
          line('VPN · распознанные выходы', data.vpn),
          if (data.exits.isNotEmpty) line('Разница с суммой всех выходов', data.difference),
          const Divider(),
          for (final (index, exit) in data.exits.indexed) line('${index + 1}. ${exit.kind.label}', exit.bytes),
          const Divider(),
          Text(
            data.vpn == null
                ? 'Не удалось подтвердить разбивку по VPN. Проверьте Clash API и повторите после передачи данных.'
                : 'Снимок за текущий сеанс. Разница может включать не показанные ядром маршруты и погрешность времени замера.',
          ),
        ],
      ],
    );
  }
}
