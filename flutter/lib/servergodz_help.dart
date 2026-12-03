// ServerGodz Support: "Help" — the customer writes to ServerGodz from the app.
// Messages land in the servergodz.co.uk support inbox as a ticket for the
// customer's account; replies from ServerGodz show up here.
//
// Works without anyone being connected (unlike the in-session Chat).
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:window_manager/window_manager.dart';

import 'common.dart' show MyTheme;
import 'mobile/pages/home_page.dart';
import 'models/platform_model.dart';

class _HelpMessage {
  final String body;
  final bool mine;
  final String author;
  final DateTime? at;
  _HelpMessage(this.body, this.mine, this.author, this.at);
}

Future<Map<String, String>> _authHeaders() async {
  final token = await bind.mainGetOption(key: 'sg-device-token');
  return {
    'Content-Type': 'application/json',
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
  };
}

Future<String> _messagesUrl() async =>
    '${await bind.mainGetApiServer()}/api/sg/messages';

/// The conversation with ServerGodz plus a box to write a new message.
class ServerGodzHelpView extends StatefulWidget {
  const ServerGodzHelpView({Key? key}) : super(key: key);

  @override
  State<ServerGodzHelpView> createState() => _ServerGodzHelpViewState();
}

class _ServerGodzHelpViewState extends State<ServerGodzHelpView> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  List<_HelpMessage> _messages = [];
  bool _linked = true;
  bool _loading = true;
  bool _sending = false;
  String _error = '';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _apply(Map<String, dynamic> body) {
    _linked = body['linked'] == true;
    _messages = ((body['messages'] as List?) ?? [])
        .map((m) => _HelpMessage(
              '${m['body'] ?? ''}',
              m['mine'] == true,
              '${m['author'] ?? ''}',
              DateTime.tryParse('${m['created_at'] ?? ''}')?.toLocal(),
            ))
        .toList();
  }

  Future<void> _load() async {
    try {
      final headers = await _authHeaders();
      if (!headers.containsKey('Authorization')) {
        if (!mounted) return;
        setState(() {
          _linked = false;
          _loading = false;
        });
        return;
      }
      final resp = await http.get(Uri.parse(await _messagesUrl()),
          headers: headers);
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _apply(body);
        _error = resp.statusCode == 200 ? '' : '${body['error'] ?? ''}';
        _loading = false;
      });
      _toBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not reach ServerGodz. Check your internet connection.';
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final resp = await http.post(Uri.parse(await _messagesUrl()),
          headers: await _authHeaders(), body: jsonEncode({'body': text}));
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        if (resp.statusCode == 200) {
          _input.clear();
          _apply(body);
          _error = '';
        } else {
          _error = '${body['error'] ?? 'Message not sent'}';
        }
      });
      _toBottom();
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Message not sent. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _toBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  String _time(DateTime? at) {
    if (at == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(at.day)}/${two(at.month)} ${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_linked) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'This app is not linked to a ServerGodz account yet.\n\n'
            'Download your personal copy from servergodz.co.uk > Remote support, '
            'or contact ServerGodz.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: _messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Need help? Write to ServerGodz here.\n'
                      'We reply in this app and in your portal.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: _messages.length,
                  itemBuilder: (context, i) {
                    final m = _messages[i];
                    return Align(
                      alignment: m.mine
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 320),
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: m.mine
                              ? MyTheme.accent.withOpacity(0.18)
                              : theme.colorScheme.surfaceVariant,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(m.body),
                            const SizedBox(height: 4),
                            Text(
                              '${m.mine ? 'You' : (m.author.isEmpty ? 'ServerGodz' : m.author)} · ${_time(m.at)}',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(_error, style: const TextStyle(color: Colors.red)),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 4000,
                    textInputAction: TextInputAction.newline,
                    decoration: const InputDecoration(
                      hintText: 'Describe the problem…',
                      counterText: '',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Send',
                  onPressed: _sending ? null : _send,
                  icon: _sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.send),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Android tab.
class ServerGodzHelpPage extends StatelessWidget implements PageShape {
  ServerGodzHelpPage({Key? key}) : super(key: key);

  @override
  final title = 'Help';

  @override
  final icon = const Icon(Icons.support_agent);

  @override
  final appBarActions = <Widget>[];

  @override
  Widget build(BuildContext context) => const ServerGodzHelpView();
}

/// Desktop: opens Help in a dialog, growing the compact window while it is open.
Future<void> showServerGodzHelpDialog(BuildContext context) async {
  Size? before;
  try {
    before = await windowManager.getSize();
    await windowManager.setSize(Size(
        math.max(before.width, 460), math.max(before.height, 640)));
  } catch (_) {}
  if (!context.mounted) return;
  await showDialog(
    context: context,
    builder: (ctx) {
      final size = MediaQuery.of(ctx).size;
      return Dialog(
        insetPadding: const EdgeInsets.all(12),
        child: SizedBox(
          width: math.min(440, size.width - 24),
          height: math.min(600, size.height - 24),
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.support_agent),
                title: const Text('Help from ServerGodz'),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(ctx).pop(),
                ),
              ),
              const Divider(height: 1),
              const Expanded(child: ServerGodzHelpView()),
            ],
          ),
        ),
      );
    },
  );
  if (before != null) {
    try {
      await windowManager.setSize(before);
    } catch (_) {}
  }
}
