import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:v2ray_box/v2ray_box.dart';
import '../localization.dart';

/// This checks the structure used by the Android service, not every core option.
String? configProblem(dynamic value, String engine) {
  if (value is! Map) return 'Expected a JSON object.';
  final outbound = value['outbounds'];
  final field = engine == 'singbox' ? 'type' : 'protocol';
  if (outbound is! List ||
      outbound.isEmpty ||
      outbound.any(
        (e) =>
            e is! Map ||
            e[field] is! String ||
            (e[field] as String).trim().isEmpty,
      )) {
    return 'Check the outbounds list and protocol fields.';
  }
  if (engine == 'singbox') {
    final inbound = value['inbounds'];
    if (inbound is! List ||
        !inbound.any(
          (e) =>
              e is Map &&
              e['type'] == 'mixed' &&
              e['listen'] == '127.0.0.1' &&
              e['listen_port'] == 10808,
        )) {
      return 'Keep the mixed inbound at 127.0.0.1:10808 for the VPN bridge.';
    }
  }
  return null;
}

class ConfigEditorPage extends StatefulWidget {
  final V2rayBox v2rayBox;
  final String configJson;
  final String configName;
  final String engine;
  final VpnMode mode;
  final bool saved;
  final Future<bool> Function(String?) onSave;
  final Future<bool> Function(String) onConnect;

  const ConfigEditorPage({
    super.key,
    required this.v2rayBox,
    required this.configJson,
    required this.configName,
    required this.engine,
    required this.mode,
    required this.saved,
    required this.onSave,
    required this.onConnect,
  });

  @override
  State<ConfigEditorPage> createState() => _ConfigEditorPageState();
}

class _ConfigEditorPageState extends State<ConfigEditorPage> {
  late final TextEditingController _ctrl;
  late String _initial;
  bool _busy = false;
  bool _valid = true;
  String _message = '';
  bool get _dirty => _ctrl.text != _initial;

  @override
  void initState() {
    super.initState();
    _initial = _format(widget.configJson);
    _ctrl = TextEditingController(text: _initial);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String _format(String json) {
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(json));
    } catch (_) {
      return json;
    }
  }

  Future<bool> _confirm(String prompt, String action) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            content: Text(context.tr(prompt)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.tr('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(context.tr(action)),
              ),
            ],
          ),
        ) ??
        false;
  }

  void _feedback(String message, {bool valid = false}) {
    if (!mounted) return;
    setState(() {
      _valid = valid;
      _message = message;
    });
  }

  Future<void> _run(String action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (action == 'reset') {
        if (!await _confirm(
              'Remove this saved JSON and return to the generated config?',
              'Reset',
            ) ||
            !mounted) {
          return;
        }
        if (await widget.onSave(null) && mounted) Navigator.pop(context);
        return;
      }
      final value = jsonDecode(_ctrl.text);
      final issue = configProblem(value, widget.engine);
      if (issue != null) {
        _feedback(context.tr(issue));
        return;
      }
      final json = jsonEncode(value);
      final error = await widget.v2rayBox.checkConfigJson(json);
      if (!mounted) return;
      if (error.isNotEmpty) {
        _feedback(error);
        return;
      }
      if (action == 'validate') {
        _feedback(
          context.tr(
            'JSON structure checked. Runtime options are checked on connection.',
          ),
          valid: true,
        );
        return;
      }
      final save = action == 'save';
      final ok = save
          ? await widget.onSave(json)
          : await widget.onConnect(json);
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.tr(
                save ? 'Saved for the next connection' : 'Connection requested',
              ),
            ),
          ),
        );
      } else {
        _feedback(context.tr(save ? 'Save failed' : 'Failed to connect'));
      }
    } on FormatException catch (e) {
      if (mounted) {
        _feedback(
          context.tr('Invalid JSON syntax: {error}', {'error': e.toString()}),
        );
      }
    } catch (e) {
      if (mounted) {
        _feedback(context.tr('Error: {error}', {'error': e.toString()}));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = [
      widget.engine == 'singbox' ? 'sing-box' : 'Xray',
      context.tr(widget.mode == VpnMode.vpn ? 'VPN' : 'Proxy'),
      context.tr(
        _dirty
            ? 'Unsaved'
            : widget.saved
            ? 'Saved JSON'
            : 'Generated',
      ),
    ].join(' · ');
    return PopScope(
      canPop: !_dirty && !_busy,
      onPopInvokedWithResult: (popped, _) async {
        if (!popped &&
            !_busy &&
            await _confirm('Discard unsaved changes?', 'Discard') &&
            context.mounted) {
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.configName, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              icon: const Icon(Icons.format_align_left),
              tooltip: context.tr('Format JSON'),
              onPressed: _busy
                  ? null
                  : () => setState(() => _ctrl.text = _format(_ctrl.text)),
            ),
            IconButton(
              icon: const Icon(Icons.copy),
              tooltip: context.tr('Copy'),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _ctrl.text));
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(context.tr('JSON copied'))),
                );
              },
            ),
            IconButton(
              icon: const Icon(Icons.check_circle_outline),
              tooltip: context.tr('Validate'),
              onPressed: _busy ? null : () => _run('validate'),
            ),
          ],
        ),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      scope,
                      style: const TextStyle(color: Color(0xFF00D9FF)),
                    ),
                  ),
                  if (widget.saved)
                    TextButton(
                      onPressed: _busy ? null : () => _run('reset'),
                      child: Text(context.tr('Reset')),
                    ),
                ],
              ),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_message.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  _message,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _valid ? Colors.greenAccent : Colors.orangeAccent,
                  ),
                ),
              ),
            Expanded(
              child: TextField(
                controller: _ctrl,
                maxLines: null,
                expands: true,
                readOnly: _busy,
                autocorrect: false,
                enableSuggestions: false,
                smartDashesType: SmartDashesType.disabled,
                smartQuotesType: SmartQuotesType.disabled,
                onChanged: (_) => setState(() => _message = ''),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 13,
                  height: 1.5,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(16),
                ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : () => _run('connect'),
                    child: Text(context.tr('Try once')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _run('save'),
                    icon: const Icon(Icons.save_outlined),
                    label: Text(context.tr('Save')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
