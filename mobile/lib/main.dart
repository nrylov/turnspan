import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'connection.dart';
import 'session_page.dart';

const mint = Color(0xff83ebbf);
const background = Color(0xff121719);
const surface = Color(0xff1b2325);

void main() => runApp(const Turnspan());

class Turnspan extends StatelessWidget {
  const Turnspan({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = ColorScheme.fromSeed(
      seedColor: mint,
      brightness: Brightness.dark,
      surface: background,
    ).copyWith(primary: mint);
    return MaterialApp(
      title: 'Turnspan',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: colors,
        scaffoldBackgroundColor: background,
        cardTheme: const CardThemeData(color: surface, elevation: 0),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: surface,
          border: OutlineInputBorder(borderSide: BorderSide.none),
        ),
      ),
      home: const StudioHome(),
    );
  }
}

class StudioHome extends StatefulWidget {
  const StudioHome({super.key});

  @override
  State<StudioHome> createState() => _StudioHomeState();
}

class _StudioHomeState extends State<StudioHome> {
  final keys = PairingStore();
  final search = TextEditingController();
  StudioSettings? settings;
  StudioConnection? studio;
  Json? snapshot;
  String? error;
  bool loading = true;
  int tab = 0;
  String? account;

  @override
  void initState() {
    super.initState();
    restore();
  }

  Future<void> restore() async {
    try {
      final saved = await keys.read();
      if (!mounted) return;
      if (saved == null) {
        setState(() => loading = false);
      } else {
        use(saved);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          loading = false;
          error = 'Could not read the saved connection. Pair the Mac again.';
        });
      }
    }
  }

  void use(StudioSettings value) {
    setState(() {
      settings = value;
      studio = SSHStudio(value, keys);
      snapshot = null;
      loading = false;
      account = null;
    });
    refresh();
  }

  Future<void> refresh({bool scan = false}) async {
    final connection = studio;
    if (loading || connection == null) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final value = await connection.snapshot(scan: scan);
      if (!mounted || studio != connection) return;
      setState(() => snapshot = value);
    } catch (issue) {
      if (mounted && studio == connection) {
        setState(() => error = issue.toString());
      }
    } finally {
      if (mounted && studio == connection) setState(() => loading = false);
    }
  }

  Future<void> connect() async {
    final value = await Navigator.of(context).push<StudioSettings>(
      MaterialPageRoute(builder: (_) => PairStudio(keys, existing: settings)),
    );
    if (value != null && mounted) use(value);
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = this.snapshot;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(['Sessions', 'Subscriptions'][tab]),
            Text(
              snapshot?['host'] as String? ?? 'Turnspan',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
        actions: [
          if (studio != null)
            IconButton(
              tooltip: 'Scan for sessions',
              onPressed: loading ? null : () => refresh(scan: true),
              icon: const Icon(Icons.refresh_rounded),
            ),
          IconButton(
            tooltip: 'Studio connection',
            onPressed: connect,
            icon: const Icon(Icons.laptop_mac_rounded),
          ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (loading) const LinearProgressIndicator(minHeight: 2),
            if (error != null && snapshot != null)
              MaterialBanner(
                content: Text(error!),
                actions: [
                  TextButton(
                    onPressed: loading ? null : refresh,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            Expanded(
              child: switch (snapshot) {
                null => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.laptop_mac_outlined,
                          color: mint,
                          size: 44,
                        ),
                        const SizedBox(height: 20),
                        Text(
                          settings == null
                              ? 'Connect to your Mac'
                              : 'Studio connection',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          error ??
                              (loading
                                  ? 'Connecting…'
                                  : 'Open your sessions and check subscription usage over Tailscale.'),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        FilledButton(
                          onPressed: loading ? null : connect,
                          child: Text(
                            settings == null
                                ? 'Pair a Mac'
                                : 'Connection settings',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                _ => tab == 0 ? sessionsView(snapshot) : usageView(snapshot),
              },
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (value) => setState(() => tab = value),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.forum_outlined),
            label: 'Sessions',
          ),
          NavigationDestination(
            icon: Icon(Icons.donut_large_rounded),
            label: 'Usage',
          ),
        ],
      ),
    );
  }

  Widget sessionsView(Json snapshot) {
    final accounts = {
      for (final item in jsonRows(snapshot['accounts']))
        item['id'] as String: item,
    };
    final term = search.text.trim().toLowerCase();
    final sessions = jsonRows(snapshot['sessions']).where((item) {
      final accountID = item['accountID'] as String;
      return (account == null || accountID == account) &&
          [item['title'], item['project'], accounts[accountID]?['name']].any(
            (value) => value is String && value.toLowerCase().contains(term),
          );
    });
    final groups = <String, List<Json>>{};
    for (final item in sessions) {
      final profile = accounts[item['accountID']];
      groups
          .putIfAbsent(profile?['provider'] as String? ?? 'Sessions', () => [])
          .add(item);
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Find a session',
              prefixIcon: Icon(Icons.search),
            ),
          ),
        ),
        SizedBox(
          height: 54,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              ChoiceChip(
                label: const Text('All accounts'),
                selected: account == null,
                onSelected: (_) => setState(() => account = null),
              ),
              for (final entry in accounts.entries)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: ChoiceChip(
                    label: Text(entry.value['name'] as String),
                    selected: account == entry.key,
                    onSelected: (selected) =>
                        setState(() => account = selected ? entry.key : null),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: refresh,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              children: [
                if (groups.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('No matching sessions.'),
                  ),
                for (final group in groups.entries)
                  Card(
                    child: ExpansionTile(
                      key: PageStorageKey(group.key),
                      initiallyExpanded: true,
                      title: Text(group.key),
                      subtitle: Text('${group.value.length} sessions'),
                      shape: const Border(),
                      children: [
                        for (final item in group.value)
                          ListTile(
                            leading: Icon(
                              item['bookmarked'] == true
                                  ? Icons.bookmark_outline
                                  : Icons.chat_bubble_outline,
                              size: 19,
                            ),
                            title: Text(
                              item['title'] as String,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                    accounts[item['accountID']]?['name'],
                                    item['project'],
                                  ]
                                  .whereType<String>()
                                  .where((value) => value.isNotEmpty)
                                  .join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    SessionPage(studio: studio!, session: item),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget usageView(Json snapshot) => RefreshIndicator(
    onRefresh: refresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        for (final item in jsonRows(snapshot['accounts']))
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item['name'] as String,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if ((item['plan'] as String).isNotEmpty)
                    Text(item['plan'] as String),
                  if (jsonRows(item['quotas']).isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text('No quota reading'),
                    ),
                  for (final quota in jsonRows(item['quotas']))
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${quota['label']} · ${(100 - (quota['used'] as num)).round()}% left',
                          ),
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: ((quota['used'] as num) / 100)
                                .clamp(0, 1)
                                .toDouble(),
                          ),
                          if (quota['resets'] case final String value)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text('Resets ${localDate(value)}'),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}

class PairStudio extends StatefulWidget {
  const PairStudio(this.keys, {super.key, this.existing});
  final PairingStore keys;
  final StudioSettings? existing;

  @override
  State<PairStudio> createState() => _PairStudioState();
}

class _PairStudioState extends State<PairStudio> {
  late final host = TextEditingController(text: widget.existing?.host);
  late final user = TextEditingController(text: widget.existing?.username);
  late final pin = TextEditingController(text: widget.existing?.fingerprint);
  late final authorization = widget.keys.authorization();
  bool connecting = false;
  String? error;

  @override
  void dispose() {
    host.dispose();
    user.dispose();
    pin.dispose();
    super.dispose();
  }

  Future<void> pair() async {
    setState(() {
      connecting = true;
      error = null;
    });
    try {
      final settings = StudioSettings.parse(host.text, user.text, pin.text);
      await SSHStudio(settings, widget.keys).snapshot();
      await widget.keys.save(settings);
      if (mounted) Navigator.pop(context, settings);
    } catch (issue) {
      if (mounted) setState(() => error = issue.toString());
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair a Mac')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Studio connection',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          const Text(
            'Use your Mac’s Tailscale address and macOS Remote Login. Pairing keeps provider sign-ins on the Mac.',
          ),
          const SizedBox(height: 18),
          for (final field in [
            (host, 'Tailscale name or IP'),
            (user, 'Mac username'),
            (pin, 'SSH fingerprint'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                controller: field.$1,
                enabled: !connecting,
                decoration: InputDecoration(labelText: field.$2),
                autocorrect: false,
                enableSuggestions: false,
                textCapitalization: TextCapitalization.none,
              ),
            ),
          const SizedBox(height: 8),
          Text('On the Mac', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            'Check the fingerprint in Terminal, then copy the restricted key to the Mac user’s ~/.ssh/authorized_keys. This preview expects the Turnspan CLI in ~/.local/bin.',
          ),
          const SizedBox(height: 8),
          const SelectableText(
            'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub',
          ),
          FutureBuilder(
            future: authorization,
            builder: (context, snapshot) => OutlinedButton.icon(
              onPressed: snapshot.data == null
                  ? null
                  : () async {
                      await Clipboard.setData(
                        ClipboardData(text: snapshot.data!),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Restricted public key copied'),
                          ),
                        );
                      }
                    },
              icon: const Icon(Icons.copy_rounded),
              label: Text(
                snapshot.hasError
                    ? 'Could not create SSH key'
                    : 'Copy restricted public key',
              ),
            ),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: connecting ? null : pair,
            child: Text(connecting ? 'Connecting…' : 'Connect'),
          ),
        ],
      ),
    ),
  );
}
