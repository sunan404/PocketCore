import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketcore/node_library.dart';
import 'package:pocketcore/pages/config_editor_page.dart';
import 'package:pocketcore/pages/logs_page.dart';
import 'package:v2ray_box/v2ray_box.dart';

const a = 'vless://demo@a.example:443#Alpha';
const b = 'trojan://demo@b.example:443#Beta';
const c = 'hy2://demo@c.example:443#Tokyo';
const source1 = 'https://one.example/feed?token=test';
const source2 = 'https://two.example/feed';

void main() {
  test(
    'normalizes multiline base64 and reports duplicates and invalid links',
    () {
      final data = base64Url
          .encode(utf8.encode('# comment\r\n$a\r\n$b\n$a\nvless://\ninvalid'))
          .replaceAll('=', '');
      final result = ParsedNodes.parse(
        '${data.substring(0, 20)}\n${data.substring(20)}',
      );
      expect(result.nodes.keys, [a, b]);
      expect(result.skipped, 3);
      expect(result.nodes[a]!.name, 'Alpha');
    },
  );
  test('VMess names and servers come from decoded JSON', () {
    final payload = base64.encode(
      utf8.encode('{"ps":"东京","add":"s.example","port":"443","id":"demo"}'),
    );
    final node = ParsedNodes.parse('vmess://$payload').nodes.values.single;
    expect(node.name, '东京');
    expect(node.server, 's.example');
  });
  test('old data remains manual even if a later subscription contains it', () {
    final old = VpnConfig.fromLink(a)
      ..ping = -2
      ..isSelected = true;
    final loaded = NodeLibrary.decode(jsonEncode([old.toJson()]));
    final next = loaded.update(ParsedNodes.parse('$a\n$b'), url: source1);
    final restored = NodeLibrary.decode(next.encode());
    final removed = restored.removeSource(restored.sourceFor(source1)!);
    expect(removed.profiles.keys, [a]);
    expect(removed.profiles[a]!.config.isSelected, isTrue);
    expect(removed.profiles[a]!.config.ping, -1);
  });
  test(
    'overlapping sources refresh independently and preserve retained edits',
    () {
      final initial = NodeLibrary.empty()
          .update(ParsedNodes.parse('$a\n$b'), url: source1, name: 'one')
          .update(ParsedNodes.parse('$b\n$c'), url: source2)
          .edit(b, 'xray/vpn', 'vpn')
          .edit(b, 'singbox/vpn', 'sing')
          .edit(b, 'xray/proxy', 'proxy');
      initial.profiles[b]!.config
        ..ping = 38
        ..isSelected = true;
      final updated = initial.update(ParsedNodes.parse(c), url: source1);
      expect(initial.profiles.length, 3);
      expect(updated.profiles.keys, [b, c]);
      expect(updated.count(updated.sourceFor(source1)!), 1);
      expect(updated.subscriptions[updated.sourceFor(source1)]!.name, 'one');
      final restored = NodeLibrary.decode(
        updated.encode(),
      ).edit(b, 'xray/proxy', null);
      expect(restored.profiles[b]!.edits, {
        'xray/vpn': 'vpn',
        'singbox/vpn': 'sing',
      });
      expect(restored.profiles[b]!.config.ping, 38);
      expect(restored.profiles[b]!.config.isSelected, isTrue);
      final removed = restored.removeSource(restored.sourceFor(source2)!);
      expect(removed.profiles.keys, [c]);
      expect(removed.profiles[c]!.sources, {restored.sourceFor(source1)});
    },
  );
  test('empty, malformed and oversized updates do not change saved data', () {
    final lib = NodeLibrary.empty().update(ParsedNodes.parse(a), url: source1);
    final before = lib.encode();
    for (final text in [
      '',
      '<html>error</html>',
      'vless://',
      'x' * (2 * 1024 * 1024 + 1),
    ]) {
      expect(
        () => lib.update(ParsedNodes.parse(text), url: source1),
        throwsA(isA<ImportFailure>()),
      );
    }
    expect(lib.encode(), before);
  });
  test(
    'downloads real loopback responses without leaking credentials in errors',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/ok') {
          req.response.write(a);
        } else if (req.uri.path == '/large') {
          req.response.write('x' * (2 * 1024 * 1024 + 1));
        } else {
          req.response.statusCode = 403;
        }
        await req.response.close();
      });
      final base = Uri(
        scheme: 'http',
        host: server.address.address,
        port: server.port,
      );
      expect(await downloadSubscription(base.resolve('/ok')), a);
      await expectLater(
        downloadSubscription(base.resolve('/bad?token=test')),
        throwsA(
          isA<ImportFailure>().having((e) => e.message, 'message', 'HTTP 403'),
        ),
      );
      await expectLater(
        downloadSubscription(base.resolve('/large')),
        throwsA(
          isA<ImportFailure>().having(
            (e) => e.message,
            'message',
            'Subscription is too large',
          ),
        ),
      );
    },
  );
  test('JSON structure checks distinguish the two cores', () {
    final config = {
      'outbounds': [
        {'type': 'direct'},
      ],
    };
    expect(configProblem([], 'xray'), isNotNull);
    expect(configProblem(config, 'xray'), isNotNull);
    expect(configProblem(config, 'singbox'), isNotNull);
    expect(
      configProblem({
        ...config,
        'inbounds': [
          {'type': 'mixed', 'listen': '127.0.0.1', 'listen_port': 10808},
        ],
      }, 'singbox'),
      isNull,
    );
    expect(
      configProblem({
        'outbounds': [
          {'protocol': 'freedom'},
        ],
      }, 'xray'),
      isNull,
    );
  });
  test('log filters and copy redaction cover common formats', () {
    expect(logLevel('Start failed: timeout'), LogLevel.error);
    expect(logLevel('[WARN] message'), LogLevel.warning);
    expect(logLevel('trace outbound'), LogLevel.debug);
    expect(logLevel('connected'), LogLevel.info);
    final output = redactLog(
      '$a $source1 password="not visible" token=secret 01234567-89ab-cdef-0123-456789abcdef authorization: Bearer private',
    );
    expect(
      output,
      '[URL] [URL] password=*** token=*** [UUID] Authorization: ***',
    );
  });
}
