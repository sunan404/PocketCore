import '../localization.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:v2ray_box/v2ray_box.dart';

enum LogLevel { error, warning, info, debug }

final _error = RegExp(
  r'\b(error|fatal|failed|failure|panic|exception|denied|refused|timeout)\b|timed out',
  caseSensitive: false,
);
final _warn = RegExp(r'\bwarn(ing)?\b', caseSensitive: false);
final _debug = RegExp(r'\b(debug|trace)\b', caseSensitive: false);

LogLevel logLevel(String line) {
  if (_error.hasMatch(line)) return LogLevel.error;
  if (_warn.hasMatch(line)) return LogLevel.warning;
  if (_debug.hasMatch(line)) return LogLevel.debug;
  return LogLevel.info;
}

String redactLog(String line) => line
    .replaceAll(
      RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false),
      '[URL]',
    )
    .replaceAll(
      RegExp(
        r'\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b',
        caseSensitive: false,
      ),
      '[UUID]',
    )
    .replaceAll(
      RegExp(r'\bauthorization\s*[:=].*', caseSensitive: false),
      'Authorization: ***',
    )
    .replaceAllMapped(
      RegExp(
        r'((?:password|passwd|token|secret|private[_-]?key|api[_-]?key)["\x27]?\s*[:=]\s*)(?:"[^"]*"|\x27[^\x27]*\x27|[^\s,}]+)',
        caseSensitive: false,
      ),
      (m) => '${m[1]}***',
    );

class LogsPage extends StatefulWidget {
  final V2rayBox v2rayBox;
  const LogsPage({super.key, required this.v2rayBox});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  final List<String> _logs = [];
  StreamSubscription<Map<String, dynamic>>? _logSub;
  final ScrollController _scrollCtrl = ScrollController();
  bool _autoScroll = true;
  bool _isLoading = true;
  String _query = '';
  LogLevel? _level;
  bool _cleared = false;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadExistingLogs();
    _startStream();
  }

  Future<void> _loadExistingLogs() async {
    try {
      final logs = await widget.v2rayBox.getLogs();
      if (mounted) {
        setState(() {
          if (!_cleared) _logs.insertAll(0, logs);
          if (_logs.length > 1000) _logs.removeRange(0, _logs.length - 1000);
          _isLoading = false;
        });
        _scrollToBottom();
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _startStream() {
    _logSub = widget.v2rayBox.watchLogs().listen((event) {
      if (event['cleared'] == true && mounted) {
        _cleared = true;
        setState(() => _logs.clear());
        return;
      }
      final msg = event['message'] as String?;
      if (msg != null && mounted) {
        setState(() {
          _logs.add(msg);
          if (_logs.length > 1000) _logs.removeAt(0);
        });
        if (_autoScroll) _scrollToBottom();
      }
    });
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 100),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _copyLogs(List<String> lines) async {
    await Clipboard.setData(
      ClipboardData(text: lines.map(redactLog).join('\n')),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.tr(
            'Filtered logs copied. Check for sensitive information before sharing.',
          ),
        ),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF2D2D44),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Future<void> _clearLogs() async {
    setState(() => _logs.clear());
    await widget.v2rayBox.clearLogs();
  }

  @override
  void dispose() {
    _logSub?.cancel();
    _search.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  Color _color(LogLevel level) => switch (level) {
    LogLevel.error => const Color(0xFFFF7474),
    LogLevel.warning => const Color(0xFFFFBB55),
    LogLevel.debug => Colors.grey,
    LogLevel.info => const Color(0xFFBBEAF0),
  };

  @override
  Widget build(BuildContext context) {
    final query = _query.toLowerCase().trim();
    final counts = <LogLevel, int>{};
    final visibleLogs = <String>[];
    for (final line in _logs) {
      if (query.isNotEmpty && !line.toLowerCase().contains(query)) continue;
      final level = logLevel(line);
      counts[level] = (counts[level] ?? 0) + 1;
      if (_level == null || _level == level) visibleLogs.add(line);
    }
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    context.tr('Live logs'),
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        _autoScroll
                            ? Icons.vertical_align_bottom
                            : Icons.vertical_align_top,
                        color: _autoScroll
                            ? const Color(0xFF00D9FF)
                            : Colors.grey,
                      ),
                      onPressed: () {
                        setState(() => _autoScroll = !_autoScroll);
                        if (_autoScroll) _scrollToBottom();
                      },
                      tooltip: _autoScroll
                          ? context.tr('Auto-scroll ON')
                          : context.tr('Auto-scroll OFF'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.copy),
                      onPressed: visibleLogs.isEmpty
                          ? null
                          : () => _copyLogs(visibleLogs),
                      tooltip: context.tr('Copy filtered logs'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_sweep),
                      onPressed: _clearLogs,
                      tooltip: context.tr('Clear'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
                hintText: context.tr('Search logs'),
                border: OutlineInputBorder(),
              ),
            ),
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                for (final level in <LogLevel?>[null, ...LogLevel.values])
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: ChoiceChip(
                      showCheckmark: false,
                      selected: _level == level,
                      selectedColor: const Color(0xFF403582),
                      label: Text(
                        level == null
                            ? context.tr('All')
                            : '${context.tr(switch (level) {
                                LogLevel.error => 'Errors',
                                LogLevel.warning => 'Warnings',
                                LogLevel.info => 'Info',
                                LogLevel.debug => 'Debug',
                              })}  ${counts[level] ?? 0}',
                        style: TextStyle(
                          color: level == null ? Colors.white : _color(level),
                        ),
                      ),
                      onSelected: (selected) {
                        setState(() => _level = selected ? level : null);
                        if (_autoScroll) _scrollToBottom();
                      },
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : visibleLogs.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.article_outlined,
                          size: 64,
                          color: Colors.grey[600],
                        ),
                        const SizedBox(height: 16),
                        Text(
                          context.tr('No matching logs'),
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _logs.isEmpty
                              ? context.tr('Connect to view core logs')
                              : context.tr('Try a different filter'),
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: visibleLogs.length,
                    itemBuilder: (context, index) {
                      final log = visibleLogs[index];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Text(
                          log,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                            color: _color(logLevel(log)),
                            height: 1.4,
                          ),
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              context.tr('{shown} / {total} entries', {
                'shown': '${visibleLogs.length}',
                'total': '${_logs.length}',
              }),
              style: TextStyle(color: Colors.grey[600], fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}
