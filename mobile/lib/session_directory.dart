import 'package:material_ui/material_ui.dart';

import 'connection.dart';
import 'session_data.dart';

class SessionDirectory extends StatefulWidget {
  const SessionDirectory({
    super.key,
    required this.snapshot,
    required this.drafts,
    required this.refresh,
    required this.open,
  });

  final Json snapshot;
  final SessionDrafts drafts;
  final Future<void> Function() refresh;
  final Future<void> Function(Json session, Json? account) open;

  @override
  State<SessionDirectory> createState() => _SessionDirectoryState();
}

class _SessionDirectoryState extends State<SessionDirectory> {
  final search = TextEditingController();
  final expanded = <String>{};
  String? accountID;
  String? project;

  Future<void> _filter(
    Map<String, Json> accounts,
    List<String> projects,
  ) async {
    String? selectedAccount = accountID;
    String? selectedProject = project;
    final result = await showModalBottomSheet<(String?, String?)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Filter sessions',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 20),
                DropdownButtonFormField<String>(
                  key: ValueKey(('account', selectedAccount)),
                  initialValue: selectedAccount ?? '',
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Account'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('All accounts'),
                    ),
                    for (final entry in accounts.entries)
                      DropdownMenuItem(
                        value: entry.key,
                        child: Text(
                          entry.value['name'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setModalState(
                    () => selectedAccount = value == '' ? null : value,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey(('project', selectedProject)),
                  initialValue: selectedProject ?? '',
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Project'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('All projects'),
                    ),
                    for (final name in projects)
                      DropdownMenuItem(
                        value: name,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (value) => setModalState(
                    () => selectedProject = value == '' ? null : value,
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => Navigator.pop(context, (
                    selectedAccount,
                    selectedProject,
                  )),
                  child: const Text('Apply filters'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context, (null, null)),
                  child: const Text('Clear filters'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || result == null) return;
    setState(() {
      accountID = result.$1;
      project = result.$2;
    });
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.drafts,
    builder: (context, _) => _directory(context),
  );

  Widget _directory(BuildContext context) {
    final accounts = {
      for (final item in jsonRows(widget.snapshot['accounts']))
        item['id'] as String: item,
    };
    final all = jsonRows(widget.snapshot['sessions']);
    final projects =
        all
            .map((entry) => entry['project'])
            .whereType<String>()
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final selectedAccount = accounts.containsKey(accountID) ? accountID : null;
    final selectedProject = projects.contains(project) ? project : null;
    final sessions = matchingSessions(
      all,
      accounts,
      query: search.text,
      accountID: selectedAccount,
      project: selectedProject,
    );
    final hasFilters = selectedAccount != null || selectedProject != null;
    final searching = search.text.trim().isNotEmpty;

    final drafts = <Json>[];
    final saved = <Json>[];
    final providers = <String, List<Json>>{};
    for (final session in sessions) {
      final pending = widget.drafts.lookup(session);
      if (pending != null &&
          (pending.text.isNotEmpty || pending.state == FollowUpState.sending)) {
        drafts.add(session);
      } else if (session['bookmarked'] == true) {
        saved.add(session);
      } else {
        final provider =
            accounts[session['accountID']]?['provider'] as String? ??
            'Sessions';
        providers.putIfAbsent(provider, () => []).add(session);
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: search,
                  onChanged: (_) => setState(() {}),
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: 'Search sessions',
                    prefixIcon: const Icon(Icons.search_rounded, size: 21),
                    suffixIcon: searching
                        ? IconButton(
                            tooltip: 'Clear search',
                            onPressed: () => setState(search.clear),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          )
                        : null,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                tooltip: hasFilters ? 'Edit active filters' : 'Filter sessions',
                onPressed: () => _filter(accounts, projects),
                icon: Badge(
                  isLabelVisible: hasFilters,
                  child: const Icon(Icons.tune_rounded),
                ),
              ),
            ],
          ),
        ),
        if (hasFilters)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                children: [
                  if (selectedAccount != null)
                    InputChip(
                      label: Text(
                        accounts[selectedAccount]!['name'] as String,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onDeleted: () => setState(() => accountID = null),
                    ),
                  if (selectedProject != null)
                    InputChip(
                      label: Text(
                        selectedProject,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onDeleted: () => setState(() => project = null),
                    ),
                ],
              ),
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: widget.refresh,
            child: ListView(
              key: const PageStorageKey('session-directory'),
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
              children: [
                if (sessions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 56,
                      horizontal: 16,
                    ),
                    child: Column(
                      children: [
                        const Icon(Icons.forum_outlined, size: 32),
                        const SizedBox(height: 12),
                        Text(
                          searching || hasFilters
                              ? 'No matches'
                              : 'No sessions yet',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          searching || hasFilters
                              ? 'Try a different search or clear the filters.'
                              : 'Sessions you start on your Mac will appear here.',
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                if (drafts.isNotEmpty)
                  _group(
                    'drafts',
                    'Drafts',
                    Icons.edit_outlined,
                    drafts,
                    accounts,
                    searching,
                  ),
                if (saved.isNotEmpty)
                  _group(
                    'saved',
                    'Saved',
                    Icons.bookmark_outline_rounded,
                    saved,
                    accounts,
                    searching,
                  ),
                for (final provider in providers.entries)
                  _group(
                    'provider:${provider.key}',
                    provider.key,
                    providerIcon(provider.key),
                    provider.value,
                    accounts,
                    searching,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _group(
    String key,
    String label,
    IconData icon,
    List<Json> sessions,
    Map<String, Json> accounts,
    bool searchActive,
  ) {
    const previewCount = 4;
    final showAll = searchActive || expanded.contains(key);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 9, 4, 5),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                Text(
                  '${sessions.length}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ),
          for (final item in sessions.take(
            showAll ? sessions.length : previewCount,
          ))
            _row(item, accounts[item['accountID']]),
          if (!searchActive && sessions.length > previewCount)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  if (showAll) {
                    expanded.remove(key);
                  } else {
                    expanded.add(key);
                  }
                }),
                child: Text(
                  showAll
                      ? 'Show fewer'
                      : 'Show ${sessions.length - previewCount} more',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _row(Json session, Json? account) {
    final metadata = [
      account?['name'],
      session['project'],
    ].whereType<String>().where((part) => part.isNotEmpty).join(' · ');
    final pending = widget.drafts.lookup(session);
    final timestamp = activityTime(session['updated'], DateTime.now());
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 2,
          ),
          title: Text(
            session['title'] as String,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            metadata,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: pending?.state == FollowUpState.unconfirmed
              ? const Tooltip(
                  message: 'Delivery unconfirmed',
                  child: Icon(Icons.info_outline, size: 17),
                )
              : Text(timestamp, style: Theme.of(context).textTheme.labelSmall),
          onTap: () async {
            await widget.open(session, account);
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }
}

IconData providerIcon(String label) => switch (label.toLowerCase()) {
  final value when value.contains('claude') => Icons.wb_sunny_outlined,
  final value when value.contains('codex') => Icons.code_rounded,
  final value when value.contains('antigravity') =>
    Icons.change_history_rounded,
  final value when value.contains('muse') => Icons.all_inclusive_rounded,
  _ => Icons.terminal_rounded,
};
