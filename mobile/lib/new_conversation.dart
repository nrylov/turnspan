import 'package:material_ui/material_ui.dart';

import 'command_picker.dart';
import 'connection.dart';
import 'session_data.dart';

class NewConversation extends StatefulWidget {
  const NewConversation({
    super.key,
    required this.studio,
    required this.accounts,
  });

  final SSHStudio studio;
  final List<Json> accounts;

  @override
  State<NewConversation> createState() => _NewConversationState();
}

class _NewConversationState extends State<NewConversation> {
  final draft = TextEditingController();
  Json? account;
  String? error;
  bool starting = false;

  List<Json> get commands => jsonRows(account?['commands']);

  @override
  void initState() {
    super.initState();
    if (widget.accounts.length == 1) account = widget.accounts.single;
  }

  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  Future<void> selectCommand(Json command) async {
    if (command['prompt'] case final String text) {
      draft.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() {});
    } else {
      if (commandQuery(draft.text) != null) draft.clear();
      setState(() {});
      await copyProviderCommand(context, command);
    }
  }

  Future<void> start() async {
    final selected = account;
    if (selected == null || starting || draft.text.trim().isEmpty) return;
    final text = draft.text.trim();
    final command = commands
        .where(
          (row) =>
              row['name'] == text.split(RegExp(r'\s+')).first.toLowerCase(),
        )
        .firstOrNull;
    if (command != null && command['kind'] != 'prompt') {
      setState(
        () => error = 'Use this command in an existing conversation or in the provider’s own interface.',
      );
      return;
    }
    setState(() {
      starting = true;
      error = null;
    });
    try {
      final result = await widget.studio.startConversation(
        selected['id'] as String,
        command?['prompt'] as String? ?? text,
      );
      if (mounted) {
        setState(() => starting = false);
        Navigator.pop(context, result);
      }
    } catch (issue) {
      if (mounted) setState(() => error = issue.toString());
    } finally {
      if (mounted) setState(() => starting = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !starting,
    child: Scaffold(
      appBar: AppBar(title: const Text('New conversation')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 660),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                DropdownButtonFormField<Json>(
                  initialValue: account,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Account'),
                  items: [
                    for (final item in widget.accounts)
                      DropdownMenuItem(
                        value: item,
                        child: Text(
                          item['name'] as String,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: starting
                      ? null
                      : (value) => setState(() => account = value),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: draft,
                  enabled: !starting,
                  minLines: 4,
                  maxLines: 10,
                  keyboardType: TextInputType.multiline,
                  decoration: const InputDecoration(
                    hintText: 'Ask a question or start a discussion…',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (!starting)
                  CommandSuggestions(
                    draft: draft.text,
                    commands: commands,
                    canCompact: false,
                    onSelect: selectCommand,
                  ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Commands',
                      onPressed: commands.isEmpty || starting
                          ? null
                          : () async {
                              final command = await showCommandPicker(
                                context,
                                commands,
                                canCompact: false,
                              );
                              if (mounted && command != null) {
                                await selectCommand(command);
                              }
                            },
                      icon: const Icon(Icons.bolt_outlined),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed:
                          starting ||
                              account == null ||
                              draft.text.trim().isEmpty
                          ? null
                          : start,
                      child: Text(
                        starting ? 'Starting…' : 'Start conversation',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
