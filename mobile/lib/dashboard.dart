import 'package:flutter/material.dart';

import 'api.dart';
import 'history.dart';
import 'session_screen.dart';
import 'theme.dart';
import 'templates.dart';
import 'ui.dart';

class Dashboard extends StatefulWidget {
  const Dashboard({
    super.key,
    required this.api,
    required this.email,
    required this.signOut,
  });
  final TroubleshootingApi api;
  final String email;
  final Future<void> Function() signOut;

  @override
  State<Dashboard> createState() => _DashboardState();
}

class _DashboardState extends State<Dashboard> {
  AccountAccess? account;
  late final history = HistoryController(widget.api);
  List<SessionSummary> recent = [];
  String? error;
  String? offline;
  bool loading = false;
  int tab = 0;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    history.dispose();
    super.dispose();
  }

  Future<void> load() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final access = await widget.api.profile();
      if (!mounted) return;
      setState(() {
        account = access;
        offline = null;
      });
      final page = await widget.api.history();
      if (!mounted) return;
      setState(() => recent = page.items);
      if (history.filter.isEmpty) {
        history.show(page);
      } else {
        await history.load();
      }
    } on Object catch (failure) {
      if (mounted) {
        setState(() {
          offline = isOffline(failure) ? errorMessage(failure) : null;
          if (offline == null) error = errorMessage(failure);
        });
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> openSession([String? id, String? problem]) async {
    final access = account;
    if (access == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionScreen(
          api: widget.api,
          access: access,
          initialId: id,
          initialProblem: problem,
        ),
      ),
    );
    if (mounted) await load();
  }

  Future<void> logout() async {
    try {
      await widget.signOut();
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not sign out. Try again.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Row(
        children: [
          BrandMark(),
          SizedBox(width: 10),
          Text('FixMate AI', style: TextStyle(fontWeight: FontWeight.w800)),
        ],
      ),
      actions: [
        IconButton(
          onPressed: loading ? null : load,
          icon: const Icon(Icons.refresh),
          tooltip: 'Refresh',
        ),
        const ThemeMenu(),
        IconButton(
          onPressed: logout,
          icon: const Icon(Icons.logout_outlined),
          tooltip: 'Sign out',
        ),
      ],
    ),
    body: SafeArea(
      bottom: false,
      child: PageColumn(
        children: [
          if (loading) const LinearProgressIndicator(minHeight: 2),
          if (offline case final message?)
            OfflineView(message, retry: load, busy: loading)
          else ...[
            if (error != null) ...[
              ErrorPanel(error!, retry: load),
              const SizedBox(height: 14),
            ],
            if (tab == 0) ...overview(context),
            if (tab == 1) HistoryView(controller: history, onOpen: openSession),
            if (tab == 2) ...planView(context),
          ],
        ],
      ),
    ),
    bottomNavigationBar: NavigationBar(
      selectedIndex: tab,
      onDestinationSelected: (index) => setState(() => tab = index),
      destinations: const [
        NavigationDestination(
          icon: Icon(Icons.dashboard_outlined),
          selectedIcon: Icon(Icons.dashboard),
          label: 'Home',
        ),
        NavigationDestination(icon: Icon(Icons.history), label: 'History'),
        NavigationDestination(
          icon: Icon(Icons.workspace_premium_outlined),
          label: 'Plan',
        ),
      ],
    ),
  );

  List<Widget> overview(BuildContext context) => [
    Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(colors: [navy, Color(0xff174b50)]),
      ),
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (account != null)
            Tag('${account!.label} access', highlighted: true),
          const SizedBox(height: 16),
          Text(
            'What needs fixing?',
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          const Text(
            'Describe the issue and get repair steps you can verify.',
            style: TextStyle(color: Color(0xffdeedeb), height: 1.4),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: mint,
              foregroundColor: navy,
            ),
            onPressed: account == null ? null : () => openSession(),
            icon: const Icon(Icons.add),
            label: const Text('New diagnosis'),
          ),
        ],
      ),
    ),
    const SizedBox(height: 16),
    const Panel(
      child: Wrap(
        spacing: 19,
        runSpacing: 12,
        children: [
          ScopeItem(Icons.wifi, 'Network'),
          ScopeItem(Icons.apps_outlined, 'Software'),
          ScopeItem(Icons.computer_outlined, 'Operating system'),
        ],
      ),
    ),
    const SizedBox(height: 22),
    Text('Quick start', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 8),
    Wrap(
      spacing: 8,
      children: [
        for (final template in quickTemplates.entries)
          ActionChip(
            label: Text(template.key),
            onPressed: account == null
                ? null
                : () => openSession(null, template.value),
          ),
      ],
    ),
    const SizedBox(height: 22),
    Row(
      children: [
        Expanded(
          child: Text(
            'Recent sessions',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        if (recent.isNotEmpty)
          TextButton(
            onPressed: () => setState(() => tab = 1),
            child: const Text('View history'),
          ),
      ],
    ),
    if (recent.isEmpty && account != null)
      const Panel(child: Text('Your diagnoses will appear here.')),
    ...recent
        .take(3)
        .map((item) => SessionTile(item, onTap: () => openSession(item.id))),
  ];

  List<Widget> planView(BuildContext context) => [
    Text('Plan and access', style: Theme.of(context).textTheme.headlineSmall),
    const SizedBox(height: 14),
    if (account != null)
      Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Tag('${account!.label} plan', highlighted: true),
            if (widget.email.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(widget.email),
              ),
            if (account!.tier == 'evaluator')
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Complimentary Premium access for evaluation.'),
              ),
          ],
        ),
      ),
    const SizedBox(height: 12),
    const Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Free',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 6),
          Text(
            'Text diagnosis, repair steps, activity logs and session history.',
          ),
        ],
      ),
    ),
    const SizedBox(height: 10),
    const Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Premium',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          SizedBox(height: 6),
          Text(
            'Everything in Free, plus screenshot analysis. Contact your FixMate AI administrator for access.',
          ),
        ],
      ),
    ),
  ];
}

class ScopeItem extends StatelessWidget {
  const ScopeItem(this.icon, this.text, {super.key});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 19, color: context.colors.primary),
      const SizedBox(width: 6),
      Text(text),
    ],
  );
}
