import 'dart:async';

import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import 'connection.dart';
import 'session_data.dart';

class SessionPage extends StatefulWidget {
  const SessionPage({
    super.key,
    required this.studio,
    required this.session,
    required this.compose,
    this.accountName,
  });

  final StudioConnection studio;
  final Json session;
  final SessionDraft compose;
  final String? accountName;

  @override
  State<SessionPage> createState() => _SessionPageState();
}

class _SessionPageState extends State<SessionPage> with WidgetsBindingObserver {
  late final draft = TextEditingController(text: widget.compose.text);
  final scroll = ScrollController();
  Json? activity;
  String? connectionError;
  bool loading = false;
  bool foreground = true;
  bool showLatest = false;
  String? lastRead;
  Timer? timer;

  bool get canSend => connectionError == null && activity?['canReply'] == true;
  bool get sending => widget.compose.state == FollowUpState.sending;

  @override
  void initState() {
    super.initState();
    widget.compose.addListener(syncDraft);
    scroll.addListener(syncScroll);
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

  void syncDraft() {
    if (!mounted) return;
    if (draft.text != widget.compose.text) draft.text = widget.compose.text;
    setState(() {});
  }

  void syncScroll() {
    if (!scroll.hasClients || scroll.position.extentAfter >= 100) return;
    if (showLatest) setState(() => showLatest = false);
  }

  void jumpToLatest() {
    if (!scroll.hasClients) return;
    scroll.animateTo(
      scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
    );
  }

  Future<void> refresh() async {
    if (loading || sending) return;
    setState(() => loading = true);
    try {
      final value = await widget.studio.activity(widget.session);
      if (!mounted) return;
      final after = jsonRows(value['messages']).lastOrNull?['id'] as String?;
      final changed = lastRead != after;
      final follow = !scroll.hasClients || scroll.position.extentAfter < 140;
      setState(() {
        activity = value;
        connectionError = null;
        lastRead = after;
        if (changed) showLatest = !follow;
      });
      if (changed && follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && scroll.hasClients) {
            scroll.jumpTo(scroll.position.maxScrollExtent);
          }
        });
      }
    } catch (issue) {
      if (mounted) setState(() => connectionError = issue.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> send() async {
    if (!canSend || sending || draft.text.trim().isEmpty) return;
    final retry = widget.compose.state == FollowUpState.unconfirmed;
    if (retry) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Send another follow-up?'),
          content: const Text(
            'The previous delivery was unconfirmed. Check the transcript for it before sending again.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Send again'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted || !canSend) return;
    }
    await widget.compose.send(
      widget.studio,
      widget.session,
      confirmRetry: retry,
    );
    if (mounted) await refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.compose.removeListener(syncDraft);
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
    final metadata = [
      widget.accountName,
      widget.session['project'],
    ].whereType<String>().where((part) => part.isNotEmpty).join(' · ');

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.session['title'] as String,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (metadata.isNotEmpty)
              Text(
                metadata,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium,
              ),
          ],
        ),
        actions: [
          if (checklist.isNotEmpty || work.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.checklist_rounded),
              tooltip: 'Plan and activity',
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                showDragHandle: true,
                builder: (context) =>
                    _PlanSheet(checklist: checklist, work: work),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (loading && data == null)
              const LinearProgressIndicator(minHeight: 2),
            if (data != null && connectionError == null)
              _StatusLine(
                icon: canSend ? Icons.reply_rounded : Icons.visibility_outlined,
                text: (data['status'] as String?) ?? 'Session available',
                detail: canSend ? null : 'Read-only',
              ),
            if (connectionError != null)
              _StatusLine(
                icon: Icons.cloud_off_outlined,
                text: 'Connection interrupted',
                detail: connectionError,
                action: TextButton(
                  onPressed: loading || sending ? null : refresh,
                  child: const Text('Retry'),
                ),
              ),
            Expanded(
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  RefreshIndicator(
                    onRefresh: refresh,
                    child: ListView.builder(
                      controller: scroll,
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(18, 8, 18, 16),
                      itemCount: messages.isEmpty && data != null
                          ? 1
                          : messages.length,
                      itemBuilder: (context, index) {
                        if (messages.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 42),
                            child: Center(
                              child: Text('No messages available yet.'),
                            ),
                          );
                        }
                        return _MessageBubble(message: messages[index]);
                      },
                    ),
                  ),
                  if (showLatest)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: FilledButton.tonalIcon(
                        onPressed: jumpToLatest,
                        icon: const Icon(
                          Icons.arrow_downward_rounded,
                          size: 17,
                        ),
                        label: const Text('Latest messages'),
                      ),
                    ),
                ],
              ),
            ),
            if (widget.compose.feedback case final String feedback)
              _StatusLine(
                icon: switch (widget.compose.state) {
                  FollowUpState.sending => Icons.schedule_rounded,
                  FollowUpState.unconfirmed => Icons.info_outline_rounded,
                  FollowUpState.accepted => Icons.check_circle_outline_rounded,
                  FollowUpState.idle => Icons.info_outline_rounded,
                },
                text: feedback,
                detail: widget.compose.state == FollowUpState.unconfirmed
                    ? 'Draft kept'
                    : null,
              ),
            if (canSend || sending || draft.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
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
                        decoration: InputDecoration(
                          hintText: canSend
                              ? 'Send a follow-up'
                              : 'Draft held on this phone',
                        ),
                        onChanged: widget.compose.edit,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Send follow-up',
                      onPressed:
                          !canSend || sending || draft.text.trim().isEmpty
                          ? null
                          : send,
                      icon: const Icon(Icons.arrow_upward_rounded),
                    ),
                  ],
                ),
              )
            else if (data != null && connectionError == null)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: Text('Open the provider to reply or review approvals.'),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.icon,
    required this.text,
    this.detail,
    this.action,
  });

  final IconData icon;
  final String text;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
    child: Row(
      children: [
        Icon(icon, size: 16, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text, style: Theme.of(context).textTheme.labelMedium),
              if (detail != null)
                Text(detail!, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
        ?action,
      ],
    ),
  );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message});
  final Json message;

  @override
  Widget build(BuildContext context) {
    final author = message['author'] as String;
    final user = author == 'You' || author == 'User';
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        constraints: BoxConstraints(
          maxWidth: user ? MediaQuery.sizeOf(context).width * 0.78 : 680,
        ),
        padding: user
            ? const EdgeInsets.all(12)
            : const EdgeInsets.symmetric(vertical: 5),
        decoration: user
            ? BoxDecoration(
                color: Theme.of(context).colorScheme.primary
                    .withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(16),
              )
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(author, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 5),
            MarkdownBody(
              data: message['text'] as String,
              selectable: true,
              imageBuilder: (_, _, alt) =>
                  Text(alt?.isNotEmpty == true ? alt! : 'Image'),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlanSheet extends StatelessWidget {
  const _PlanSheet({required this.checklist, required this.work});
  final List<Json> checklist;
  final List<Json> work;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListView(
      children: [
        if (checklist.isNotEmpty) const ListTile(title: Text('Plan')),
        for (final item in checklist)
          ListTile(
            leading: Icon(
              item['status'] == 'completed'
                  ? Icons.check_circle_outline
                  : Icons.circle_outlined,
            ),
            title: Text(item['text'] as String),
          ),
        if (work.isNotEmpty) const ListTile(title: Text('Activity')),
        for (final item in work.reversed)
          ListTile(
            title: Text(item['title'] as String),
            subtitle: Text('${item['kind']} · ${item['state']}'),
          ),
      ],
    ),
  );
}
