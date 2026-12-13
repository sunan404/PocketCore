import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketcore/main.dart';
import 'package:pocketcore/node_library.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:v2ray_box/v2ray_box.dart';
import 'package:v2ray_box/v2ray_box_platform_interface.dart';

class FakePlatform extends V2rayBoxPlatform {
  String? started;
  String? selectedEngine;
  @override
  Future<String> resolveEngine(String link) async => 'xray';
  @override
  Future<String> generateConfig(String configLink) async =>
      '{"outbounds":[{"protocol":"freedom"}]}';
  @override
  Future<String> checkConfigJson(String configJson) async => '';
  @override
  Future<bool> checkVpnPermission() async => true;
  @override
  Future<bool> startWithJson(
    String configJson,
    String name, {
    String? engine,
  }) async {
    started = configJson;
    selectedEngine = engine;
    return true;
  }

  @override
  Future<void> setup() async {}
  @override
  Future<bool> changeConfigOptions(String optionsJson) async => true;
  @override
  Future<bool> setNotificationStopButtonText(String text) async => true;
  @override
  Future<VpnMode> getServiceMode() async => VpnMode.vpn;
  @override
  Future<String> getCoreEngine() async => 'xray';
  @override
  Future<Map<String, dynamic>> getCoreInfo() async => {};
  @override
  Future<bool> getDebugMode() async => false;
  @override
  Future<PerAppProxyMode> getPerAppProxyMode() async => PerAppProxyMode.off;
  @override
  Future<List<AppInfo>> getInstalledPackages() async => [];
  @override
  Future<String> getPingTestUrl() async => 'https://example.com';
  @override
  Future<Map<String, int>> getTotalTraffic() async => {};
  @override
  Future<List<String>> getLogs() async => [
    '[INFO] ready',
    '[ERROR] failed',
    '[WARN] test',
  ];
  @override
  Stream<Map<String, dynamic>> watchAlerts() => const Stream.empty();
  @override
  Stream<VpnStatus> watchStatus() => const Stream.empty();
  @override
  Stream<VpnStats> watchStats() => const Stream.empty();
  @override
  Stream<Map<String, dynamic>> watchLogs() => const Stream.empty();
}

Future<void> pumpApp(WidgetTester tester) async {
  await tester.pumpWidget(const V2RayBoxApp());
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    V2rayBoxPlatform.instance = FakePlatform();
  });

  testWidgets('language selection updates the UI and persists after restart', (
    tester,
  ) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    await pumpApp(tester);
    expect(find.text('Connect'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    expect(find.text('Language'), findsOneWidget);
    await tester.tap(find.text('简体中文'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('连接'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getString('app_language'),
      'zh',
    );

    await tester.pumpWidget(const SizedBox());
    await pumpApp(tester);
    expect(find.text('连接'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.settings_outlined));
    await tester.pump();
    await tester.tap(find.text('English'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Connect'), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getString('app_language'),
      'en',
    );
  });

  testWidgets('follows the system language on first launch', (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [
      Locale('zh', 'CN'),
    ];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    await pumpApp(tester);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('日志'), findsOneWidget);
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await settle(tester);
  }

  const link = 'vless://demo@example.com:443#Alpha';
  const edited = '{"outbounds":[{"protocol":"blackhole"}]}';

  testWidgets('manual import preview, edit, save, restart and connect', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpApp(tester);
    await tap(tester, find.byTooltip('Add subscription or node'));
    await tap(tester, find.text('Enter Manually'));
    await tester.enterText(find.byType(TextField), link);
    await tap(tester, find.text('Import'));
    expect(find.text('Import preview'), findsOneWidget);
    await tap(tester, find.text('Import'));
    expect(find.text('Alpha'), findsOneWidget);
    await tap(tester, find.text('Alpha'));
    await tap(tester, find.byIcon(Icons.more_vert));
    await tap(tester, find.text('View / Edit JSON'));
    await tester.enterText(find.byType(TextField), '[]');
    await tap(tester, find.text('Save'));
    expect(find.text('Expected a JSON object.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), edited);
    await tap(tester, find.text('Save'));
    final prefs = await SharedPreferences.getInstance();
    expect(
      NodeLibrary.decode(
        prefs.getString('vpn_configs'),
      ).profiles[link]!.edits['xray/vpn'],
      edited,
    );
    await tester.pumpWidget(const SizedBox());
    await pumpApp(tester);
    await tap(tester, find.text('Disconnected'));
    final platform = V2rayBoxPlatform.instance as FakePlatform;
    expect(platform.started, edited);
    expect(platform.selectedEngine, 'xray');
  });

  testWidgets(
    'Chinese subscription view, search, delete and reset saved JSON',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final lib = NodeLibrary.empty()
          .update(
            ParsedNodes.parse(link),
            url: 'https://example.com/feed?token=secret',
            name: '订阅 A',
          )
          .edit(link, 'xray/vpn', edited);
      SharedPreferences.setMockInitialValues({
        'app_language': 'zh',
        'vpn_configs': lib.encode(),
      });
      await pumpApp(tester);
      expect(find.textContaining('secret'), findsNothing);
      await tap(tester, find.text('订阅 A'));
      expect(find.text('显示全部'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'other');
      await settle(tester);
      expect(find.text('没有匹配的节点'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'vless');
      await settle(tester);
      await tap(tester, find.byIcon(Icons.more_vert));
      await tap(tester, find.text('查看或编辑 JSON'));
      await tap(tester, find.text('重置'));
      await tap(tester, find.text('重置').last);
      final prefs = await SharedPreferences.getInstance();
      expect(
        NodeLibrary.decode(
          prefs.getString('vpn_configs'),
        ).profiles[link]!.edits,
        isEmpty,
      );
      await tap(tester, find.byIcon(Icons.delete_outline));
      await tap(tester, find.text('删除'));
      expect(
        NodeLibrary.decode(prefs.getString('vpn_configs')).profiles,
        isEmpty,
      );
    },
  );

  testWidgets('temporary connection does not overwrite the saved JSON', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final lib = NodeLibrary.empty()
        .update(ParsedNodes.parse(link))
        .edit(link, 'xray/vpn', edited);
    SharedPreferences.setMockInitialValues({'vpn_configs': lib.encode()});
    await pumpApp(tester);
    await tap(tester, find.byIcon(Icons.more_vert));
    await tap(tester, find.text('View / Edit JSON'));
    const temporary = '{"outbounds":[{"protocol":"freedom"}]}';
    await tester.enterText(find.byType(TextField), temporary);
    await tester.pump();
    expect(find.textContaining('Unsaved'), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    await tap(tester, find.text('Try once'));
    final prefs = await SharedPreferences.getInstance();
    expect(
      NodeLibrary.decode(
        prefs.getString('vpn_configs'),
      ).profiles[link]!.edits['xray/vpn'],
      edited,
    );
    expect((V2rayBoxPlatform.instance as FakePlatform).started, temporary);
  });

  testWidgets('log severity and text filters combine', (tester) async {
    await pumpApp(tester);
    await tap(tester, find.byIcon(Icons.article_outlined));
    await tap(tester, find.textContaining('Errors'));
    expect(find.text('[ERROR] failed'), findsOneWidget);
    expect(find.text('[INFO] ready'), findsNothing);
    await tester.enterText(find.byType(TextField), 'ready');
    await settle(tester);
    expect(find.text('No matching logs'), findsOneWidget);
    await tap(tester, find.text('All'));
    expect(find.text('[INFO] ready'), findsOneWidget);
  });
}
