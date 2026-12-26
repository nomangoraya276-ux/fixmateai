import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'ui.dart';

class HistoryController extends ChangeNotifier {
  HistoryController(this.api);
  final TroubleshootingApi api;

  HistoryFilter filter = const HistoryFilter();
  List<SessionSummary> items = [];
  String? after;
  String? error;
  bool offline = false;
  bool loading = false;
  int _request = 0;
  bool _disposed = false;

  void show(HistoryPage page) {
    _request++;
    items = page.items;
    after = page.nextCursor;
    error = null;
    loading = false;
    notifyListeners();
  }

  Future<void> apply(HistoryFilter value) {
    filter = value;
    items = [];
    after = null;
    return load();
  }

  Future<void> load({bool more = false}) async {
    if (more && (loading || after == null)) return;
    // A newer request replaces this one, so late replies are ignored.
    final request = ++_request;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final page = await api.history(
        after: more ? after : null,
        filter: filter,
      );
      if (_disposed || request != _request) return;
      items = [
        if (more) ...items,
        ...page.items.where(
          (item) => !more || !items.any((entry) => entry.id == item.id),
        ),
      ];
      after = page.nextCursor;
    } on Object catch (failure) {
      if (_disposed || request != _request) return;
      error = errorMessage(failure);
      offline = isOffline(failure);
    }
    loading = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class HistoryView extends StatefulWidget {
  const HistoryView({
    super.key,
    required this.controller,
    required this.onOpen,
  });
  final HistoryController controller;
  final void Function(String id) onOpen;

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  HistoryController get controller => widget.controller;
  late final search = TextEditingController(text: controller.filter.query);
  Timer? typing;

  static const categories = {
    null: 'All',
    'network': 'Network',
    'software': 'Software',
    'operating_system': 'Operating system',
  };
  static const statuses = {
    null: 'Any status',
    'resolved': 'Resolved',
    'unresolved': 'Unresolved',
  };

  @override
  void dispose() {
    typing?.cancel();
    search.dispose();
    super.dispose();
  }

  void searchFor(String text) {
    typing?.cancel();
    final query = text.trim();
    final filter = controller.filter;
    if (query == filter.query) return;
    controller.apply(
      HistoryFilter(
        category: filter.category,
        status: filter.status,
        query: query,
      ),
    );
  }

  Widget choices(
    Map<String?, String> options,
    String? selected,
    void Function(String? value) choose,
  ) => Wrap(
    spacing: 8,
    children: [
      for (final option in options.entries)
        ChoiceChip(
          label: Text(option.value),
          selected: selected == option.key,
          onSelected: (_) => choose(option.key),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final filter = controller.filter;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Troubleshooting history',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 14),
          TextField(
            controller: search,
            maxLength: 200,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              labelText: 'Search past sessions',
              prefixIcon: Icon(Icons.search),
              counterText: '',
            ),
            onChanged: (text) {
              typing?.cancel();
              typing = Timer(
                const Duration(milliseconds: 500),
                () => searchFor(text),
              );
            },
            onSubmitted: searchFor,
          ),
          const SizedBox(height: 8),
          choices(
            categories,
            filter.category,
            (value) => controller.apply(
              HistoryFilter(
                category: value,
                status: filter.status,
                query: filter.query,
              ),
            ),
          ),
          choices(
            statuses,
            filter.status,
            (value) => controller.apply(
              HistoryFilter(
                category: filter.category,
                status: value,
                query: filter.query,
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (controller.loading) const LinearProgressIndicator(minHeight: 2),
          if (controller.error case final error?)
            controller.offline
                ? OfflineView(error, retry: controller.load)
                : ErrorPanel(error, retry: controller.load),
          if (controller.items.isEmpty &&
              !controller.loading &&
              controller.error == null)
            Panel(
              child: Text(
                filter.isEmpty
                    ? 'No troubleshooting sessions yet.'
                    : 'No sessions match your choices.',
              ),
            ),
          for (final item in controller.items)
            SessionTile(item, onTap: () => widget.onOpen(item.id)),
          if (controller.after != null)
            OutlinedButton(
              onPressed: controller.loading
                  ? null
                  : () => controller.load(more: true),
              child: const Text('Load more sessions'),
            ),
        ],
      );
    },
  );
}

class SessionTile extends StatelessWidget {
  const SessionTile(this.item, {super.key, required this.onTap});
  final SessionSummary item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: context.colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        leading: Icon(
          Icons.receipt_long_outlined,
          color: context.colors.primary,
        ),
        title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${statusLabel(item.status)} · ${item.attemptCount} attempts · ${MaterialLocalizations.of(context).formatShortDate(item.updatedAt.toLocal())}',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    ),
  );
}
