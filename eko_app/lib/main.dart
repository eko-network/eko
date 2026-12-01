import 'dart:ui';

import 'package:eko_app/interfaces/notification_helper.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:overlay_support/overlay_support.dart';
import 'package:eko_app/providers/theme_provider.dart';
import 'package:eko_app/utilities/app_log.dart';
import 'package:eko_app/utilities/dev_auto_login.dart';
import 'package:eko_app/utilities/logo_service.dart';
import 'package:eko_app/utilities/provider_debugger.dart';
import 'package:eko_app/utilities/shared_pref_service.dart';
import 'package:eko_app/utilities/supabase_ref.dart';
import 'package:eko_app/localization/generated/app_localizations.dart';
import 'package:eko_app/widgets/scaffolds/check_version.dart';
import 'utilities/router.dart';
import 'package:eko_app/utilities/platform.dart' as platform;
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> _checkFirstInstall() async {
  if (!PrefsService.notFirstInstall) {
    if (!kDebugMode && Supabase.instance.client.auth.currentSession != null) {
      debugPrint('[Auth] first install with a stored session, signing out');
      await Supabase.instance.client.auth.signOut();
    }
    await PrefsService.markNotFirstInstall();
  }
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb &&
      (platform.isAndroid || platform.isLinux) &&
      args.contains('--unifiedpush-bg')) {
    await AppLog.init('push');
    await PrefsService.init();
    await NotificationHelper.bootstrapUnifiedPushBackground(args);
    return;
  }
  usePathUrlStrategy();
  // before Supabase, which restores and maybe refreshes the session on init
  await AppLog.init('app');
  AppLifecycleListener(
    onStateChange: (s) => debugPrint('[Lifecycle] ${s.name}'),
  );
  await Future.wait([PrefsService.init(), initSupabase()]);
  // setupLocator();
  //protected/dependent services
  await Future.wait([_checkFirstInstall(), LogoService.init()]);
  // login from env when in debug mode
  await devAutoLogin();

  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  final List<ProviderObserver>? observers = kDebugMode
      ? [ProviderDebuggerObserver()]
      : null;
  runApp(ProviderScope(observers: observers, child: MyApp()));
}

class MyApp extends ConsumerWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = ref.watch(colorThemeProvider);

    return OverlaySupport(
      child: MaterialApp.router(
        onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
        title: 'eko',
        debugShowCheckedModeBanner: false,
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          dragDevices: PointerDeviceKind.values.toSet(),
        ),
        theme: ThemeData(
          fontFamily: platform.isLinux ? 'Inter' : null,
          fontFamilyFallback: platform.isLinux ? ['NotoEmoji'] : null,
          colorScheme: theme,
          useMaterial3: true,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          splashFactory: NoSplash.splashFactory,
          tabBarTheme: TabBarThemeData(
            overlayColor: WidgetStatePropertyAll(Colors.transparent),
          ),
        ),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [
          Locale('en'), // English
          Locale('es'), // Spanish
          Locale('hi'), // Hindi
          Locale('id'), // Indonesian
        ],
        // Bridges theme and localizations to dependencies still on
        // package:flutter/material.dart
        // ignore: deprecated_member_use
        builder: (context, child) =>
            MaterialUiCompatibilityBridge(child: CheckVersion(child: child)),
        routerConfig: ref.watch(goRouterProvider),
      ),
    );
  }
}
