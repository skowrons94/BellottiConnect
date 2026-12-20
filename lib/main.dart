import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'desktop.dart';
import 'keep_alive.dart';
import 'notify.dart';
import 'shortcuts.dart';
import 'ui/home.dart';
import 'ui/webdaq_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await App.init();
  runApp(const BellottiConnect());
  await Desktop.i.start();
  await startMobileShortcuts();
  await initNotifications();
  startDaqWatch();
  startKeepAlive();
}

const seed = Color(0xFF1F6F8B);

class BellottiConnect extends StatelessWidget {
  const BellottiConnect({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: App.i.themeMode,
      builder: (context, mode, _) => MaterialApp(
        title: 'Bellotti Connect',
        debugShowCheckedModeBanner: false,
        navigatorKey: navigatorKey,
        scaffoldMessengerKey: messengerKey,
        themeMode: mode,
        theme: appTheme(ColorScheme.fromSeed(seedColor: seed)),
        darkTheme: appTheme(ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)),
        // Readable line lengths in a wide desktop window.
        builder: (context, child) => ColoredBox(
          color: Theme.of(context).colorScheme.surface,
          child: Center(
            child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: child),
          ),
        ),
        home: const HomeScreen(),
      ),
    );
  }
}

ThemeData appTheme(ColorScheme scheme) => ThemeData(
  colorScheme: scheme,
  appBarTheme: AppBarTheme(backgroundColor: scheme.surface, scrolledUnderElevation: 0, centerTitle: false),
  cardTheme: CardThemeData(
    elevation: 0,
    margin: EdgeInsets.zero,
    color: scheme.surfaceContainerLow,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
    ),
  ),
  snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder()),
);
