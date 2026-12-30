import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'screens/home_screen.dart';
import 'state/app_state.dart';

void main() => runApp(const PostosApp());

class PostosApp extends StatefulWidget {
  const PostosApp({super.key});
  @override State<PostosApp> createState() => _PostosAppState();
}

class _PostosAppState extends State<PostosApp> {
  final _state = AppState();

  @override void dispose() { _state.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) {
    return ListenableBuilder(listenable: _state, builder: (context, _) {
      final escuro = _state.temaEscuro;
      SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: escuro ? Brightness.light : Brightness.dark,
        statusBarBrightness: escuro ? Brightness.dark : Brightness.light,
      ));
      return MaterialApp(
        title: 'De Olho no Posto',
        debugShowCheckedModeBanner: false,
        themeMode: escuro ? ThemeMode.dark : ThemeMode.light,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF0E7C66), brightness: Brightness.light),
          scaffoldBackgroundColor: const Color(0xFFE9EEF2),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF0E7C66), brightness: Brightness.dark),
          scaffoldBackgroundColor: const Color(0xFF0B1220),
        ),
        home: HomeScreen(state: _state),
      );
    });
  }
}
