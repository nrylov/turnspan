import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'connection.dart';
import 'new_conversation.dart';
import 'session_data.dart';
import 'session_directory.dart';
import 'session_page.dart';

const mint = Color(0xff83ebbf);
const background = Color(0xff121719);
const surface = Color(0xff1b2325);

void main() => runApp(const Turnspan());

class Turnspan extends StatelessWidget {
  const Turnspan({super.key});

  @override
  Widget build(BuildContext context) {
    final colors =
        ColorScheme.fromSeed(
          seedColor: mint,
          brightness: Brightness.dark,
          surface: background,
        ).copyWith(
          primary: mint,
          onSurface: const Color(0xffedf3f1),
          onSurfaceVariant: const Color(0xffb9c8c3),
        );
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
  SessionDrafts drafts = SessionDrafts();
  final storage = PageStorageBucket();
  StudioSettings? settings;
  SSHStudio? studio;
  Json? snapshot;
  String? error;
  bool loading = true;
  int tab = 0;

  void selectTab(int value) {
    if (value == tab) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => tab = value);
  }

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
    } catch (issue) {
      if (mounted) {
        setState(() {
          loading = false;
          error = issue is StudioException
              ? issue.toString()
              : 'Could not read the saved connection. Pair the Mac again.';
        });
      }
    }
  }

  void use(StudioSettings value) {
    setState(() {
      final previous = settings;
      if (previous?.fingerprint != value.fingerprint ||
          previous?.username != value.username) {
        drafts.dispose();
        drafts = SessionDrafts();
      }
      settings = value;
      studio = SSHStudio(value, keys);
      snapshot = null;
      loading = false;
    });
    refresh();
  }

  Future<void> refresh({bool scan = false, bool usage = false}) async {
    final connection = studio;
    if (loading || connection == null) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final value = usage
          ? await connection.refreshUsage()
          : await connection.snapshot(scan: scan);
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

  Future<void> newConversation() async {
    final connection = studio;
    if (connection == null) return;
    final accounts = jsonRows(snapshot?['accounts']);
    final result = await Navigator.of(context).push<Json>(
      MaterialPageRoute(
        builder: (_) => NewConversation(studio: connection, accounts: accounts),
      ),
    );
    if (!mounted || studio != connection || result == null) return;
    final session = result['session'] as Json;
    final account = accounts.firstWhere(
      (item) => item['id'] == session['accountID'],
    );
    if (result['notice'] case final String notice) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(notice)));
    }
    refresh();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SessionPage(
          studio: connection,
          session: session,
          accountName: account['name'] as String?,
          compose: drafts.forSession(session),
        ),
      ),
    );
  }

  @override
  void dispose() {
    drafts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = this.snapshot;
    final wide = MediaQuery.sizeOf(context).width >= 850;
    final content = Column(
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
                      onPressed: loading
                          ? null
                          : settings == null
                          ? connect
                          : refresh,
                      child: Text(
                        settings == null ? 'Pair a Mac' : 'Retry connection',
                      ),
                    ),
                    if (settings != null && !loading)
                      TextButton(
                        onPressed: connect,
                        child: const Text('Connection settings'),
                      ),
                  ],
                ),
              ),
            ),
            _ => PageStorage(
              bucket: storage,
              child: IndexedStack(
                index: tab,
                children: [
                  SessionDirectory(
                    snapshot: snapshot,
                    drafts: drafts,
                    refresh: refresh,
                    open: (session, account) async {
                      final connection = studio;
                      if (connection == null) return;
                      FocusManager.instance.primaryFocus?.unfocus();
                      await Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => SessionPage(
                            studio: connection,
                            session: session,
                            accountName: account?['name'] as String?,
                            compose: drafts.forSession(session),
                          ),
                        ),
                      );
                    },
                  ),
                  usageView(snapshot),
                ],
              ),
            ),
          },
        ),
      ],
    );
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
          if (tab == 0 &&
              snapshot?['canStartConversation'] == true &&
              jsonRows(snapshot?['accounts']).isNotEmpty)
            IconButton(
              tooltip: 'New conversation',
              onPressed: newConversation,
              icon: const Icon(Icons.add_comment_outlined),
            ),
          if (studio != null)
            IconButton(
              tooltip: tab == 0 ? 'Scan for sessions' : 'Recheck usage',
              onPressed: loading
                  ? null
                  : () => refresh(scan: tab == 0, usage: tab == 1),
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
        bottom: wide,
        child: wide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: tab,
                    onDestinationSelected: selectTab,
                    labelType: NavigationRailLabelType.all,
                    destinations: const [
                      NavigationRailDestination(
                        icon: Icon(Icons.forum_outlined),
                        label: Text('Sessions'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(Icons.donut_large_rounded),
                        label: Text('Usage'),
                      ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: content),
                ],
              )
            : content,
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: selectTab,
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

  Widget usageView(Json snapshot) => RefreshIndicator(
    onRefresh: () => refresh(usage: true),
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
                  if (item['usageError'] case final String issue)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        issue,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    )
                  else if (jsonRows(item['quotas']).isEmpty)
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
  String? pendingFingerprint;
  String? error;
  int pairingAttempt = 0;

  bool get cameraPairing => switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };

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

  Future<void> scan() async {
    final code = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const PairingScanner()));
    if (code == null || !mounted) return;
    final attempt = ++pairingAttempt;
    bool current() => mounted && attempt == pairingAttempt;
    setState(() {
      connecting = true;
      error = null;
    });
    try {
      final offer = MobilePairingOffer.parse(code);
      if (DateTime.now().isAfter(offer.expires)) {
        throw const StudioException(
          'This code expired. Show a new code on your Mac.',
        );
      }
      final bridge = SSHStudio(offer.settings, widget.keys);
      final fingerprint = MobilePairingOffer.fingerprintSuffix(
        await widget.keys.identity(),
      );
      var approved = await bridge.requestPairing(offer);
      if (!current()) return;
      setState(() => pendingFingerprint = fingerprint);
      while (current() && !approved && DateTime.now().isBefore(offer.expires)) {
        await Future<void>.delayed(const Duration(seconds: 3));
        if (!current() || !DateTime.now().isBefore(offer.expires)) break;
        approved = await bridge.requestPairing(offer);
      }
      if (approved && current()) {
        await bridge.snapshot();
        if (!current()) return;
        await widget.keys.save(offer.settings);
        if (mounted && attempt == pairingAttempt) {
          Navigator.pop(context, offer.settings);
        }
        return;
      }
      if (current()) {
        throw const StudioException(
          'Pairing timed out. Show a new code on your Mac and try again.',
        );
      }
    } catch (issue) {
      if (current()) setState(() => error = issue.toString());
    } finally {
      if (current()) {
        setState(() {
          connecting = false;
          pendingFingerprint = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Pair a Mac')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                'Connect to your Mac',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                cameraPairing
                    ? 'In Turnspan on your Mac, click Pair a phone in the toolbar. Use the same Tailscale network on both devices.'
                    : 'Connect this computer and your Mac to the same Tailscale network. Enable Remote Login on your Mac.',
              ),
              const SizedBox(height: 18),
              if (pendingFingerprint case final String fingerprint) ...[
                Text(
                  'Approve this phone on your Mac',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                SelectableText('Fingerprint ends in $fingerprint'),
                const SizedBox(height: 10),
                const LinearProgressIndicator(minHeight: 2),
                TextButton(
                  onPressed: () => setState(() {
                    pairingAttempt++;
                    connecting = false;
                    pendingFingerprint = null;
                  }),
                  child: const Text('Cancel pairing'),
                ),
              ] else if (cameraPairing)
                FilledButton.icon(
                  onPressed: connecting ? null : scan,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: Text(connecting ? 'Connecting…' : 'Scan pairing code'),
                ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              ExpansionTile(
                title: const Text('Manual setup'),
                initiallyExpanded: !cameraPairing || widget.existing != null,
                children: [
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
                  Text(
                    'On the Mac',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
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
                                    content: Text(
                                      'Restricted public key copied',
                                    ),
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
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: connecting ? null : pair,
                    child: Text(connecting ? 'Connecting…' : 'Connect'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class PairingScanner extends StatefulWidget {
  const PairingScanner({super.key});

  @override
  State<PairingScanner> createState() => _PairingScannerState();
}

class _PairingScannerState extends State<PairingScanner> {
  bool scanned = false;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan pairing code')),
    body: SafeArea(
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Point the camera at the code shown in Turnspan on your Mac.',
            ),
          ),
          Expanded(
            child: MobileScanner(
              errorBuilder: (context, error) => const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Camera unavailable. Enable camera access in Settings or use Manual setup.',
                  ),
                ),
              ),
              onDetect: (capture) {
                if (scanned) return;
                for (final barcode in capture.barcodes) {
                  final value = barcode.rawValue;
                  if (value != null && value.startsWith('turnspan-pair-v1:')) {
                    scanned = true;
                    Navigator.pop(context, value);
                    return;
                  }
                }
              },
            ),
          ),
        ],
      ),
    ),
  );
}
