import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'design/theme.dart';
import 'design/widgets/app_background.dart';
import 'tools/speed/speed_screen.dart';

/// Caliber — a precision GPS speedometer.
///
/// A single-instrument app: the speedometer *is* the app, so it opens straight
/// onto the dial rather than through a launcher grid. Everything else — the trip
/// history, the dial settings — hangs off that one screen.
void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Starts portrait; the speedometer itself opens up to landscape while it is on
  // screen (a dash mount is a landscape posture) and hands the lock back on the
  // way out. See SpeedScreen.
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const ProviderScope(child: CaliberApp()));
}

class CaliberApp extends StatelessWidget {
  const CaliberApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Caliber',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),

      // Dark-only by design — a speedometer is read at night with dark-adapted
      // eyes on a dark road. See AppColors.
      themeMode: ThemeMode.dark,

      // Mounted once, above the navigator, so the carbon backdrop rasterises a
      // single time and survives every push.
      builder: (context, child) =>
          AppBackground(child: child ?? const SizedBox.shrink()),

      home: const SpeedScreen(),
    );
  }
}
