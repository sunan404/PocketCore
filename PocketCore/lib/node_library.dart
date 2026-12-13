import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:v2ray_box/v2ray_box.dart';

const _maxBytes = 2 * 1024 * 1024;

class ImportFailure implements Exception {
  final String message;
  const ImportFailure(this.message);
}

Future<String> downloadSubscription(Uri address) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  Future<String> read() async {
    final request = await client.getUrl(address);
    final response = await request.close();
    if (response.statusCode != 200) {
      throw ImportFailure('HTTP ${response.statusCode}');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxBytes) {
        throw const ImportFailure('Subscription is too large');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }

  try {
    return await read().timeout(const Duration(seconds: 25));
  } on TimeoutException {
    throw const ImportFailure('Request timed out');
  } on ImportFailure {
    rethrow;
  } catch (_) {
    // HttpException can contain the full URL and subscription credentials.
    throw const ImportFailure(
      'Download failed. Check the address and network.',
    );
  } finally {
    client.close(force: true);
  }
}

String _decode(String data) => utf8.decode(
  base64Url.decode(base64Url.normalize(data.replaceAll(RegExp(r'\s'), ''))),
);

VpnConfig _parseNode(String link) {
  if (!link.contains('://') || !VpnConfig.isValidLink(link)) {
    throw const FormatException();
  }
  final uri = Uri.parse(link);
  final config = VpnConfig.fromLink(link);
  if (uri.scheme == 'vmess' && uri.userInfo.isEmpty) {
    final payload =
        jsonDecode(_decode(link.substring(8).split('#').first)) as Map;
    final host = (payload['add'] as String).trim();
    final port = int.parse(payload['port'].toString());
    final name = (payload['ps'] as String?)?.trim() ?? '';
    if (host.isEmpty ||
        port < 1 ||
        port > 65535 ||
        (payload['id'] as String).isEmpty) {
      throw const FormatException();
    }
    return config.copyWith(
      server: host,
      port: port,
      name: name.isEmpty ? host : name,
    );
  }
  if (uri.scheme == 'ss' && uri.userInfo.isEmpty) {
    final decoded = Uri.parse(
      'ss://${_decode(link.substring(5).split(RegExp(r'[#?]')).first)}',
    );
    if (decoded.host.isEmpty || decoded.userInfo.isEmpty || decoded.port == 0) {
      throw const FormatException();
    }
    return config.copyWith(
      server: decoded.host,
      port: decoded.port,
      name: uri.fragment.isEmpty ? decoded.host : config.name,
    );
  }
  if (uri.host.isEmpty ||
      (uri.scheme != 'ssr' &&
          uri.port == 0 &&
          !const ['hy', 'hy2', 'hysteria', 'hysteria2'].contains(uri.scheme))) {
    throw const FormatException();
  }
  return config;
}

class ParsedNodes {
  final Map<String, VpnConfig> nodes;
  final int skipped;
  ParsedNodes._(this.nodes, this.skipped);

  factory ParsedNodes.parse(String input) {
    if (utf8.encode(input).length > _maxBytes) {
      throw const ImportFailure('Subscription is too large');
    }
    var text = input.trim();
    if (!text.contains('://')) {
      try {
        text = _decode(text);
      } on FormatException {
        throw const ImportFailure(
          'Unsupported subscription content. Use a list of links or a Base64 list.',
        );
      }
    }
    final nodes = <String, VpnConfig>{};
    var skipped = 0;
    for (final line in const LineSplitter().convert(text)) {
      final link = line.trim();
      if (link.isEmpty || link.startsWith('#')) continue;
      if (nodes.containsKey(link)) {
        skipped++;
        continue;
      }
      try {
        nodes[link] = _parseNode(link);
      } catch (_) {
        skipped++;
      }
    }
    if (nodes.isEmpty) {
      throw const ImportFailure('No usable nodes. Your library is unchanged.');
    }
    return ParsedNodes._(nodes, skipped);
  }
}

class Subscription {
  final String url;
  final DateTime updated;
  final String name;
  Subscription(this.url, this.updated, this.name);

  Map<String, dynamic> toJson() => {
    'url': url,
    'updated': updated.toIso8601String(),
    'name': name,
  };
}

class NodeProfile {
  final VpnConfig config;
  // Zero denotes a manual import, including nodes from the original app.
  final Set<int> sources;
  final Map<String, String> edits;
  NodeProfile(this.config, this.sources, this.edits);

  NodeProfile withSources(Set<int> next) => NodeProfile(config, next, edits);

  Map<String, dynamic> toJson() => {
    ...config.toJson(),
    if (config.ping == -2) 'ping': -1,
    'sources': sources.toList(),
    'edits': edits,
  };
}

class NodeLibrary {
  final Map<String, NodeProfile> profiles;
  final Map<int, Subscription> subscriptions;

  NodeLibrary._(this.profiles, this.subscriptions);
  factory NodeLibrary.empty() => NodeLibrary._({}, {});

  factory NodeLibrary.decode(String? json) {
    if (json == null) return NodeLibrary.empty();
    final data = jsonDecode(json);
    final legacy = data is List;
    final library = NodeLibrary.empty();
    if (!legacy) {
      (data['subscriptions'] as Map).forEach((key, value) {
        library.subscriptions[int.parse(key)] = Subscription(
          value['url'],
          DateTime.parse(value['updated']),
          value['name'],
        );
      });
    }
    for (final item in legacy ? data : data['nodes'] as List) {
      final config = VpnConfig.fromJson(item);
      if (config.ping == -2) config.ping = -1;
      library.profiles[config.link] = NodeProfile(
        config,
        legacy ? {0} : Set<int>.from(item['sources']),
        legacy ? {} : Map<String, String>.from(item['edits']),
      );
    }
    return library;
  }

  String encode() => jsonEncode({
    'subscriptions': subscriptions.map(
      (id, source) => MapEntry(id.toString(), source.toJson()),
    ),
    'nodes': profiles.values.map((profile) => profile.toJson()).toList(),
  });

  int? sourceFor(String url) => subscriptions.keys
      .where((key) => subscriptions[key]!.url == url)
      .firstOrNull;
  int count(int id) =>
      profiles.values.where((node) => node.sources.contains(id)).length;

  // Stage changes without altering the live library before confirmation.
  NodeLibrary update(ParsedNodes input, {String? url, String? name}) {
    final next = {...subscriptions};
    var source = 0;
    if (url != null) {
      source =
          sourceFor(url) ??
          (subscriptions.isEmpty
              ? 1
              : subscriptions.keys.reduce((a, b) => a > b ? a : b) + 1);
      next[source] = Subscription(
        url,
        DateTime.now(),
        name ?? next[source]?.name ?? Uri.parse(url).host,
      );
    }
    final result = {...profiles};
    if (source != 0) {
      for (final entry in profiles.entries) {
        final node = entry.value;
        if (!node.sources.contains(source) ||
            input.nodes.containsKey(entry.key)) {
          continue;
        }
        final owners = {...node.sources}..remove(source);
        if (owners.isEmpty) {
          result.remove(entry.key);
        } else {
          result[entry.key] = node.withSources(owners);
        }
      }
    }
    input.nodes.forEach((link, config) {
      final old = profiles[link];
      result[link] = old == null
          ? NodeProfile(config, {source}, {})
          : old.withSources({...old.sources, source});
    });
    return NodeLibrary._(result, next);
  }

  NodeLibrary removeSource(int id) {
    if (!subscriptions.containsKey(id)) throw ArgumentError.value(id);
    final result = <String, NodeProfile>{};
    profiles.forEach((link, node) {
      final owners = {...node.sources}..remove(id);
      if (owners.isNotEmpty) result[link] = node.withSources(owners);
    });
    return NodeLibrary._(result, {...subscriptions}..remove(id));
  }

  NodeLibrary removeNode(String link) =>
      NodeLibrary._({...profiles}..remove(link), subscriptions);

  NodeLibrary edit(String link, String scope, String? json) {
    final node = profiles[link]!;
    final edits = {...node.edits};
    if (json == null) {
      edits.remove(scope);
    } else {
      edits[scope] = json;
    }
    return NodeLibrary._({
      ...profiles,
      link: NodeProfile(node.config, node.sources, edits),
    }, subscriptions);
  }
}
