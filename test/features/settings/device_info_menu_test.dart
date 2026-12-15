import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hiddify/core/localization/translations.dart';
import 'package:hiddify/core/preferences/preferences_provider.dart';
import 'package:hiddify/features/profile/notifier/active_profile_notifier.dart';
import 'package:hiddify/features/profile/protection/config_public_key_tile.dart';
import 'package:hiddify/features/settings/overview/sections/subscription_page.dart';
import 'package:hiddify/features/settings/overview/settings_page.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Translations translations;

  setUp(() async => translations = await AppLocale.ru.build());

  for (final (layout, width) in [('mobile', 400.0), ('desktop', 1280.0)]) {
    testWidgets('device info opens from the settings menu on $layout', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        'subscription_user_agent': 'Trail test client',
        'subscription_hwid': 'test-device',
      });
      final container = ProviderContainer(
        overrides: [
          translationsProvider.overrideWith((ref) => translations),
          hasAnyProfileProvider.overrideWith((ref) => Stream.value(false)),
          configPublicKeyProvider.overrideWith((ref) => 'test-public-key'),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() => container.read(sharedPreferencesProvider.future));
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => SettingsPage(),
            routes: [
              for (final name in [
                'general',
                'chainOptions',
                'autoSelect',
                'routingOptions',
                'dnsOptions',
                'inboundOptions',
                'tlsTricks',
                'logs',
                'about',
              ])
                GoRoute(name: name, path: name, builder: (_, _) => const SizedBox.shrink()),
              GoRoute(name: 'subscriptionOptions', path: 'device', builder: (_, _) => const SubscriptionPage()),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('Сведения об устройстве');
      expect(title, findsNothing);

      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(MenuItemButton, 'Сведения об устройстве'), findsOneWidget);

      await tester.tap(title);
      await tester.pumpAndSettle();
      expect(find.byType(SubscriptionPage), findsOneWidget);
      expect(find.text(translations.pages.settings.general.subscriptionUserAgent), findsOneWidget);
      final publicKey = find.textContaining('test-public-key');
      await tester.scrollUntilVisible(publicKey, 200);
      expect(publicKey, findsOneWidget);
    });
  }
}
