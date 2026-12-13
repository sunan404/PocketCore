import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:v2ray_box/v2ray_box.dart';

import 'localization.dart';
import 'pages/home_page.dart';
import 'pages/logs_page.dart';
import 'pages/settings_page.dart';

void main() {
  runApp(const V2RayBoxApp());
}

class V2RayBoxApp extends StatefulWidget {
  const V2RayBoxApp({super.key});

  @override
  State<V2RayBoxApp> createState() => _V2RayBoxAppState();
}

class _V2RayBoxAppState extends State<V2RayBoxApp> {
  String _language = 'system';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _loadLanguage();
  }

  Future<void> _loadLanguage() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('app_language');
    if (!mounted) return;
    setState(() {
      _language = const ['system', 'zh', 'en'].contains(saved)
          ? saved!
          : 'system';
      _loaded = true;
    });
  }

  Future<void> _setLanguage(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_language', value);
    if (mounted) setState(() => _language = value);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PocketCore',
      debugShowCheckedModeBanner: false,
      locale: _language == 'system' ? null : Locale(_language),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.dark(
          primary: const Color(0xFF6C5CE7),
          secondary: const Color(0xFF00D9FF),
          surface: const Color(0xFF1A1A2E),
          onSurface: Colors.white,
        ),
        scaffoldBackgroundColor: const Color(0xFF0F0F1A),
        cardTheme: CardThemeData(
          color: const Color(0xFF1A1A2E),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
        fontFamily: 'Roboto',
      ),
      home: _loaded
          ? MainShell(language: _language, onLanguageChanged: _setLanguage)
          : const Scaffold(body: Center(child: CircularProgressIndicator())),
    );
  }
}

class MainShell extends StatefulWidget {
  final String language;
  final Future<void> Function(String) onLanguageChanged;
  const MainShell({
    super.key,
    required this.language,
    required this.onLanguageChanged,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final V2rayBox _v2rayBox = V2rayBox();
  int _currentIndex = 0;
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final language = widget.language == 'system'
          ? WidgetsBinding.instance.platformDispatcher.locale.languageCode
          : widget.language;
      await _v2rayBox.initialize(
        notificationStopButtonText: language == 'zh' ? '断开' : 'Disconnect',
      );
    } catch (e) {
      debugPrint('Init error: $e');
    }
    if (mounted) setState(() => _isInitialized = true);
  }

  @override
  void didUpdateWidget(covariant MainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isInitialized && oldWidget.language != widget.language) {
      final language = widget.language == 'system'
          ? WidgetsBinding.instance.platformDispatcher.locale.languageCode
          : widget.language;
      _v2rayBox.setNotificationStopButtonText(
        language == 'zh' ? '断开' : 'Disconnect',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final pages = [
      HomePage(v2rayBox: _v2rayBox, visible: _currentIndex == 0),
      LogsPage(v2rayBox: _v2rayBox),
      SettingsPage(
        v2rayBox: _v2rayBox,
        language: widget.language,
        onLanguageChanged: widget.onLanguageChanged,
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (i) => setState(() => _currentIndex = i),
        backgroundColor: const Color(0xFF1A1A2E),
        indicatorColor: const Color(0xFF6C5CE7).withValues(alpha: 0.3),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.home_outlined),
            selectedIcon: const Icon(Icons.home),
            label: context.tr('Connect'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.article_outlined),
            selectedIcon: const Icon(Icons.article),
            label: context.tr('Logs'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_outlined),
            selectedIcon: const Icon(Icons.settings),
            label: context.tr('Settings'),
          ),
        ],
      ),
    );
  }
}
