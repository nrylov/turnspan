import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'connection.dart';

List<Json> jsonRows(Object? value) =>
    value is List ? value.whereType<Json>().toList() : [];

String localDate(String raw) {
  final date = DateTime.tryParse(raw)?.toLocal();
  if (date == null) return '';
  return '${date.month}/${date.day} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

class SessionPage extends StatefulWidget {
  const SessionPage({super.key, required this.studio, required this.session});

  final StudioConnection studio;
  final Json session;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> with WidgetsBindingObserver {
  final draft = TextEditingController();
  final scroll = ScrollController();
  Json? activity;
  String? error;
  bool loading = false;
  bool sending = false;
  bool foreground = true;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
    timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (foreground) refresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) refresh();
  }

  Future<void> refresh() async {
    if (loading || sending) return;
    setState(() => loading = true);
    try {
      final value = await widget.studio.activity(widget.session);
      if (!mounted) return;
      final before = jsonRows(activity?['messages']).lastOrNull?['id'];
      final after = jsonRows(value['messages']).lastOrNull?['id'];
      final follow = !scroll.hasClients || scroll.position.extentAfter < 200;
      setState(() {
        activity = value;
        error = null;
      });
      if (follow && before != after) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && scroll.hasClients) {
            scroll.jumpTo(scroll.position.maxScrollExtent);
          }
        });
      }
    } catch (issue) {
      if (mounted) setState(() => error = issue.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> send() async {
    final text = draft.text;
    if (sending || text.trim().isEmpty || activity?['canReply'] != true) return;
    if (utf8.encode(text).length >= 32 * 1024) {
      setState(() => error = 'Enter a follow-up under 32 KB.');
      return;
    }
    setState(() {
      sending = true;
      error = null;
    });
    var delivered = false;
    try {
      await widget.studio.reply(widget.session, text);
      delivered = true;
      if (!mounted) return;
      if (draft.text == text) draft.clear();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Follow-up accepted')));
    } catch (issue) {
      if (mounted) setState(() => error = issue.toString());
    } finally {
      if (mounted) setState(() => sending = false);
    }
    if (delivered && mounted) await refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    draft.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = activity;
    final messages = jsonRows(data?['messages']);
    final checklist = jsonRows(data?['checklist']);
    final work = jsonRows(data?['work']);
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.session['title'] as String,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (checklist.isNotEmpty || work.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.checklist_rounded),
              tooltip: 'Plan and activity',
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                showDragHandle: true,
                builder: (context) => SafeArea(
                  child: ListView(
                    children: [
                      if (checklist.isNotEmpty)
                        const ListTile(title: Text('Plan')),
                      for (final item in checklist)
                        ListTile(
                          leading: Icon(
                            item['status'] == 'completed'
                                ? Icons.check_circle_outline
                                : Icons.circle_outlined,
                          ),
                          title: Text(item['text'] as String),
                        ),
                      if (work.isNotEmpty)
                        const ListTile(title: Text('Activity')),
                      for (final item in work.reversed)
                        ListTile(
                          title: Text(item['title'] as String),
                          subtitle: Text('${item['kind']} · ${item['state']}'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (data != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    [widget.session['project'], data['status']]
                        .whereType<String>()
                        .where((value) => value.isNotEmpty)
                        .join(' · '),
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ),
            if (loading && data == null)
              const LinearProgressIndicator(minHeight: 2),
            if (error != null)
              MaterialBanner(
                content: Text(error!),
                actions: [
                  TextButton(
                    onPressed: loading || sending ? null : refresh,
                    child: const Text('Refresh'),
                  ),
                ],
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: refresh,
                child: ListView.builder(
                  controller: scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                  itemCount: messages.isEmpty && data != null
                      ? 1
                      : messages.length,
                  itemBuilder: (context, index) {
                    if (messages.isEmpty) {
                      return const ListTile(
                        title: Text('No messages available yet.'),
                      );
                    }
                    final message = messages[index];
                    final user =
                        message['author'] == 'You' ||
                        message['author'] == 'User';
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      color: user
                          ? Theme.of(context).colorScheme.primary
                                .withValues(alpha: 0.08)
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              message['author'] as String,
                              style: Theme.of(context).textTheme.labelMedium,
                            ),
                            const SizedBox(height: 6),
                            MarkdownBody(
                              data: message['text'] as String,
                              selectable: true,
                              imageBuilder: (_, _, alt) => Text(
                                alt?.isNotEmpty == true ? alt! : 'Image',
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (data?['canReply'] == true)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: draft,
                        minLines: 1,
                        maxLines: 5,
                        enabled: !sending,
                        keyboardType: TextInputType.multiline,
                        decoration: const InputDecoration(
                          hintText: 'Send a follow-up',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Send follow-up',
                      onPressed: sending || draft.text.trim().isEmpty
                          ? null
                          : send,
                      icon: const Icon(Icons.arrow_upward_rounded),
                    ),
                  ],
                ),
              )
            else if (data != null)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: Text(
                  'Read-only here. Use the provider for input or approvals.',
                ),
              ),
          ],
        ),
      ),
    );
  }
}
