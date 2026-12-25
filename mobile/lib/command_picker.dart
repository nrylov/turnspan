import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'connection.dart';

String? commandQuery(String text) {
  final value = text.trimLeft().toLowerCase();
  return value.startsWith('/') && !RegExp(r'\s').hasMatch(value) ? value : null;
}

String commandDestination(Json command, {required bool canCompact}) {
  return switch (command['kind']) {
    'prompt' => 'Insert prompt',
    'compact' when canCompact => 'Run in Turnspan',
    _ => 'Copy for provider',
  };
}

Future<Json?> showCommandPicker(
  BuildContext context,
  List<Json> commands, {
  required bool canCompact,
}) => showModalBottomSheet<Json>(
  context: context,
  showDragHandle: true,
  builder: (context) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        const ListTile(title: Text('Commands')),
        for (final command in commands)
          ListTile(
            title: Text(command['name'] as String),
            subtitle: Text(
              "${command['detail']} · ${commandDestination(command, canCompact: canCompact)}",
            ),
            onTap: () => Navigator.pop(context, command),
          ),
      ],
    ),
  ),
);

class CommandSuggestions extends StatelessWidget {
  const CommandSuggestions({
    super.key,
    required this.draft,
    required this.commands,
    required this.onSelect,
    required this.canCompact,
  });

  final String draft;
  final List<Json> commands;
  final void Function(Json) onSelect;
  final bool canCompact;

  @override
  Widget build(BuildContext context) {
    final query = commandQuery(draft);
    if (query == null) return const SizedBox.shrink();
    final matches = commands.where(
      (command) => (command['name'] as String).startsWith(query),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final command in matches.take(2))
          ListTile(
            dense: true,
            title: Text(command['name'] as String),
            subtitle: Text(
              "${command['detail']} · ${commandDestination(command, canCompact: canCompact)}",
            ),
            onTap: () => onSelect(command),
          ),
      ],
    );
  }
}

Future<void> copyProviderCommand(BuildContext context, Json command) async {
  final name = command['name'] as String;
  await Clipboard.setData(ClipboardData(text: name));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied $name for the provider’s app or CLI.')),
    );
  }
}
