import 'package:flutter_test/flutter_test.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/features/app_based_routing/model/per_app_proxy_mode.dart';
import 'package:hiddify/features/settings/overview/sections/routing_options_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late Translations t;
  setUp(() async => t = await AppLocale.ru.build());
  testWidgets('Russian VPN choices fit a narrow screen and respond to taps on the labels', (tester) async {
    var mode = AppProxyMode.exclude;
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
            child: StatefulBuilder(
              builder: (_, update) => Column(
                children: [
                  AppRoutingChoices(mode: mode, translations: t, onChanged: (next) => update(() => mode = next)),
                  Text(mode.listTitle(t)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(t.pages.settings.routing.appBasedRouting.title, 'VPN для приложений');
    expect(find.text('Приложения без VPN'), findsOneWidget);
    await tester.tap(find.text('Только для выбранных'));
    await tester.pumpAndSettle();
    expect(find.text('Приложения через VPN'), findsOneWidget);
    await tester.tap(find.text('Для всех, кроме выбранных'));
    await tester.pumpAndSettle();
    expect(mode, AppProxyMode.exclude);
    expect(tester.takeException(), isNull);
  });
}
