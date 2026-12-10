import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketcore/main.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:v2ray_box/v2ray_box.dart';
import 'package:v2ray_box/v2ray_box_platform_interface.dart';

class FakePlatform extends V2rayBoxPlatform {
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
  Future<List<String>> getLogs() async => [];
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
    expect((await SharedPreferences.getInstance()).getString('app_language'), 'en');
  });

  testWidgets('follows the system language on first launch', (tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    await pumpApp(tester);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('日志'), findsOneWidget);
  });
}
