import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'ui/home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await App.init();
  runApp(const BellottiConnect());
}

class BellottiConnect extends StatelessWidget {
  const BellottiConnect({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF1F6F8B);
    return MaterialApp(
      title: 'Bellotti Connect',
      debugShowCheckedModeBanner: false,
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: messengerKey,
      theme: _theme(ColorScheme.fromSeed(seedColor: seed)),
      darkTheme: _theme(ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark)),
      // Readable line lengths in a wide desktop window.
      builder: (context, child) => ColoredBox(
        color: Theme.of(context).colorScheme.surface,
        child: Center(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 900), child: child),
        ),
      ),
      home: const HomeScreen(),
    );
  }
}

ThemeData _theme(ColorScheme scheme) => ThemeData(
  colorScheme: scheme,
  cardTheme: CardThemeData(
    elevation: 0,
    color: scheme.surfaceContainerLow,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: scheme.outlineVariant),
    ),
  ),
);
