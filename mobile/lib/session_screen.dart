import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'api.dart';
import 'report.dart';
import 'share.dart';
import 'ui.dart';
import 'voice.dart';

class SessionScreen extends StatefulWidget {
  const SessionScreen({
    super.key,
    required this.api,
    required this.access,
    this.initialId,
    this.initialProblem,
    this.voice,
  });
  final TroubleshootingApi api;
  final AccountAccess access;
  final String? initialId;
  final String? initialProblem;
  final VoiceInput? voice;

  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> {
  late final String id = widget.initialId ?? newSessionId();
  late final problem = TextEditingController(text: widget.initialProblem);
  final feedback = TextEditingController();
  final picker = ImagePicker();
  late final VoiceInput voice = widget.voice ?? DeviceVoice();

  /// Ticks that are still being saved, by attempt number.
  final ticks = <int, Set<int>>{};
  Future<void> saving = Future.value();
  bool listening = false;
  int dictation = 0;
  TroubleshootingSession? session;
  Uint8List? screenshot;
  String? screenshotName;
  String? error;
  String? offline;
  int? pending;
  Timer? poller;
  bool submitting = false;
  bool picking = false;
  bool reading = false;
  int revision = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialId != null) refresh();
  }

  @override
  void dispose() {
    poller?.cancel();
    if (listening) voice.stop();
    problem.dispose();
    feedback.dispose();
    super.dispose();
  }

  void showSession(TroubleshootingSession value) {
    if (!mounted) return;
    setState(() {
      session = value;
      offline = null;
      revision++;
    });
    // The server has the submitted attempt, so its inputs are no longer needed.
    if (pending case final number? when value.attempts.length >= number) {
      pending = null;
      feedback.clear();
      setState(() {
        screenshot = null;
        screenshotName = null;
      });
    }
    updatePolling();
  }

  void updatePolling() {
    if (session != null && (submitting || session!.running)) {
      poller ??= Timer.periodic(
        const Duration(seconds: 3),
        (_) => refresh(silent: true),
      );
    } else {
      poller?.cancel();
      poller = null;
    }
  }

  void showFailure(Object failure) {
    setState(() {
      if (isOffline(failure)) {
        offline = errorMessage(failure);
      } else {
        error = errorMessage(failure);
      }
    });
  }

  /// Retry after losing the connection. This only reads from the server, so it
  /// can never start a diagnosis or use an attempt.
  Future<void> reconnect() async {
    if (reading) return;
    setState(() {
      reading = true;
      error = null;
    });
    try {
      showSession(await widget.api.get(id));
    } on Object catch (failure) {
      if (!mounted) return;
      final neverSaved =
          failure is ApiException &&
          failure.status == 404 &&
          session == null &&
          widget.initialId == null;
      if (!isOffline(failure)) setState(() => offline = null);
      if (!neverSaved) showFailure(failure);
    } finally {
      if (mounted) setState(() => reading = false);
    }
  }

  Future<bool> refresh({bool silent = false}) async {
    if (reading) return false;
    final startedAt = revision;
    setState(() {
      reading = true;
      if (!silent) error = null;
    });
    try {
      final value = await widget.api.get(id);
      if (mounted && startedAt == revision) showSession(value);
      return true;
    } on Object catch (failure) {
      if (mounted && !silent) showFailure(failure);
      return false;
    } finally {
      if (mounted) setState(() => reading = false);
    }
  }

  Future<void> chooseScreenshot() async {
    if (picking || submitting || !widget.access.screenshotAccess) return;
    setState(() {
      picking = true;
      error = null;
    });
    try {
      final file = await picker.pickImage(source: ImageSource.gallery);
      if (file == null || !mounted) return;
      if (await file.length() > 5 * 1024 * 1024) {
        throw const ApiException('Choose a screenshot smaller than 5 MiB.');
      }
      final bytes = await file.readAsBytes();
      if (mounted) {
        setState(() {
          screenshot = bytes;
          screenshotName = file.name;
        });
      }
    } on Object catch (failure) {
      if (mounted) setState(() => error = errorMessage(failure));
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> stopListening() async {
    setState(() => listening = false);
    try {
      await voice.stop();
    } on Object {
      // Recognition had already ended.
    }
  }

  /// Adds spoken words after what is already typed, so it can still be edited.
  Future<void> dictate() async {
    if (listening) return stopListening();
    final typed = problem.text.trim();
    final current = ++dictation;
    setState(() {
      listening = true;
      error = null;
    });
    var started = false;
    try {
      started = await voice.start(
        onWords: (words) {
          if (!mounted || current != dictation) return;
          final text = typed.isEmpty ? words : '$typed $words';
          problem.text = text.length > 3000 ? text.substring(0, 3000) : text;
        },
        onStopped: () {
          if (mounted && current == dictation) {
            setState(() => listening = false);
          }
        },
      );
    } on Object {
      // Reported below.
    }
    if (!mounted || started || current != dictation) return;
    setState(() {
      listening = false;
      error = 'Voice input is not available. Allow microphone access, or type the problem.';
    });
  }

  Future<void> diagnose() async {
    if (submitting || picking || session?.running == true) return;
    final description = problem.text.trim();
    final observation = feedback.text.trim();
    if (session == null && description.length < 10) {
      setState(() => error = 'Describe the issue in at least 10 characters.');
      return;
    }
    if (session?.latest?.status == 'completed' && observation.isEmpty) {
      setState(
        () =>
            error = 'Describe what happened when you tried the previous steps.',
      );
      return;
    }
    FocusScope.of(context).unfocus();
    if (listening) {
      dictation++;
      stopListening();
    }
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      final current = session ?? await widget.api.create(id, description);
      if (!mounted) return;
      showSession(current);
      if (current.status != 'draft' && current.status != 'active') return;
      final number = current.attempts.length + 1;
      pending = number;
      final value = await widget.api.attempt(
        id,
        number,
        observation,
        screenshot,
      );
      if (!mounted) return;
      showSession(value);
    } on Object catch (failure) {
      if (!mounted) return;
      final reachable = session != null && await refresh(silent: true);
      if (!mounted) return;
      if (reachable) {
        setState(() => error = errorMessage(failure));
      } else {
        showFailure(failure);
      }
    } finally {
      if (mounted) {
        setState(() => submitting = false);
        updatePolling();
      }
    }
  }

  Set<int> checkedSteps(Attempt attempt) =>
      ticks[attempt.number] ?? attempt.checkedSteps;

  void tick(Attempt attempt, int step, bool done) {
    final next = {...checkedSteps(attempt)};
    done ? next.add(step) : next.remove(step);
    setState(() => ticks[attempt.number] = next);
    // Saves run one after another so an older one cannot win.
    saving = saving.then((_) async {
      try {
        final value = await widget.api.check(id, attempt.number, next);
        if (mounted && identical(ticks[attempt.number], next)) {
          ticks.remove(attempt.number);
          showSession(value);
        }
      } on Object {
        if (mounted && identical(ticks[attempt.number], next)) {
          setState(() {
            ticks.remove(attempt.number);
            error = 'Your tick was not saved. Check your connection.';
          });
        }
      }
    });
  }

  Future<void> exportReport(TroubleshootingSession value) async {
    try {
      await shareReport(value);
    } on Object {
      if (mounted) {
        setState(() => error = 'Could not create the report. Try again.');
      }
    }
  }

  Future<void> delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this session?'),
        content: const Text(
          'Its problem, attempts and feedback are removed for good.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || submitting) return;
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      await widget.api.delete(id);
      if (mounted) Navigator.of(context).pop();
    } on Object catch (failure) {
      if (mounted) showFailure(failure);
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  Future<void> resolve() async {
    final latest = session?.latest;
    if (latest == null || submitting || picking) return;
    setState(() {
      submitting = true;
      error = null;
    });
    try {
      final value = await widget.api.resolve(
        id,
        latest.number,
        feedback.text.trim(),
      );
      if (mounted) showSession(value);
    } on Object catch (failure) {
      if (!mounted) return;
      final reachable = await refresh(silent: true);
      if (!mounted) return;
      if (reachable) {
        setState(() => error = errorMessage(failure));
      } else {
        showFailure(failure);
      }
    } finally {
      if (mounted) {
        setState(() => submitting = false);
        updatePolling();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = session;
    final initial = current == null || current.attempts.isEmpty;
    final isLoading = widget.initialId != null && current == null && reading;
    final canRun = current == null
        ? widget.initialId == null
        : (current.status == 'draft' || current.status == 'active') &&
              current.attempts.length < widget.access.maxAttempts;
    final canResolve =
        current?.latest?.status == 'completed' &&
        (current?.status == 'active' || current?.status == 'exhausted');
    final active = submitting || current?.running == true;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          current == null && widget.initialId == null
              ? 'New diagnosis'
              : 'Troubleshooting',
        ),
        actions: [
          if (current != null || widget.initialId != null)
            IconButton(
              onPressed: reading ? null : () => refresh(),
              icon: const Icon(Icons.refresh),
              tooltip: 'Refresh session',
            ),
          if (current != null && current.attempts.isNotEmpty)
            IconButton(
              onPressed: active ? null : () => exportReport(current),
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: 'Share PDF report',
            ),
          if (current != null)
            IconButton(
              onPressed: active ? null : delete,
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete session',
            ),
        ],
      ),
      body: SafeArea(
        child: PageColumn(
          children: offline != null
              ? [OfflineView(offline!, retry: reconnect, busy: reading)]
              : [
                  if (isLoading || active)
                    const LinearProgressIndicator(minHeight: 3),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    ErrorPanel(
                      error!,
                      retry: current == null && widget.initialId != null
                          ? () => refresh()
                          : null,
                    ),
                  ],
                  if (current == null && widget.initialId == null) ...[
                    Text(
                      'Describe the problem',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Include your device or OS, the symptoms and any error message.',
                      style: TextStyle(color: context.colors.onSurfaceVariant),
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: problem,
                      enabled: !active,
                      minLines: 4,
                      maxLines: 7,
                      maxLength: 3000,
                      decoration: const InputDecoration(
                        labelText: 'What happened?',
                        alignLabelWithHint: true,
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: active ? null : dictate,
                        icon: Icon(
                          listening ? Icons.stop_circle : Icons.mic_none,
                        ),
                        label: Text(
                          listening ? 'Stop listening' : 'Speak instead',
                        ),
                      ),
                    ),
                    Text(
                      "Your phone's speech service turns speech into text. Check it before sending.",
                      style: TextStyle(
                        color: context.colors.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (current != null) ...[
                    const SizedBox(height: 10),
                    Panel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Tag(
                                statusLabel(current.status),
                                highlighted: current.status == 'resolved',
                              ),
                              Tag(
                                '${current.attempts.length} / ${widget.access.maxAttempts} attempts',
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Text(
                            current.problem,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ],
                      ),
                    ),
                    if (current.status == 'exhausted')
                      const Padding(
                        padding: EdgeInsets.only(top: 14),
                        child: Text('This session has used all five attempts.'),
                      ),
                    if (current.latest case final latest?) ...[
                      const SizedBox(height: 16),
                      AttemptPanel(
                        key: ValueKey(latest.number),
                        attempt: latest,
                        checked: checkedSteps(latest),
                        onTick: active
                            ? null
                            : (step, done) => tick(latest, step, done),
                      ),
                    ],
                  ],
                  if (canRun || canResolve) ...[
                    const SizedBox(height: 16),
                    if (!initial)
                      TextField(
                        controller: feedback,
                        enabled: !active,
                        minLines: 2,
                        maxLines: 4,
                        maxLength: 1500,
                        decoration: InputDecoration(
                          labelText:
                              canRun && current.latest?.status == 'completed'
                              ? 'What happened after trying the steps?'
                              : 'Additional observations (optional)',
                          alignLabelWithHint: true,
                        ),
                      ),
                    if (canRun) ...[
                      attachment(),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: active || picking ? null : diagnose,
                        icon: const Icon(Icons.auto_awesome),
                        label: Text(
                          active
                              ? 'Diagnosing…'
                              : initial
                              ? 'Run diagnosis'
                              : 'Run another attempt',
                        ),
                      ),
                    ],
                    if (canResolve)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: OutlinedButton.icon(
                          onPressed: active || picking ? null : resolve,
                          icon: const Icon(Icons.check_circle_outline),
                          label: const Text('Mark resolved'),
                        ),
                      ),
                  ],
                  if ((current?.attempts.length ?? 0) > 1) ...[
                    const SizedBox(height: 24),
                    Text(
                      'Previous attempts',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 10),
                    ...current!.attempts.reversed
                        .skip(1)
                        .map(
                          (attempt) => Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Panel(
                              padding: 0,
                              child: ExpansionTile(
                                title: Text('Attempt ${attempt.number}'),
                                subtitle: Text(
                                  attempt.status == 'failed'
                                      ? 'Interrupted or failed'
                                      : 'Diagnosis available',
                                ),
                                children: [
                                  AttemptDetails(
                                    attempt: attempt,
                                    checked: checkedSteps(attempt),
                                    onTick: active
                                        ? null
                                        : (step, done) =>
                                              tick(attempt, step, done),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                  ],
                ],
        ),
      ),
    );
  }

  Widget attachment() => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              widget.access.screenshotAccess
                  ? Icons.image_outlined
                  : Icons.lock_outline,
              color: context.colors.primary,
            ),
            const SizedBox(width: 9),
            const Expanded(
              child: Text(
                'Screenshot analysis',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            const Tag('Premium'),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          widget.access.screenshotAccess
              ? 'Optional. Crop out passwords or other private information before attaching.'
              : 'Available on Premium and evaluator plans.',
          style: TextStyle(color: context.colors.onSurfaceVariant),
        ),
        if (widget.access.screenshotAccess)
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  onPressed: submitting || picking || session?.running == true
                      ? null
                      : chooseScreenshot,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: Text(
                    screenshotName ?? 'Attach screenshot',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (screenshot != null)
                IconButton(
                  tooltip: 'Remove screenshot',
                  onPressed: submitting || picking
                      ? null
                      : () => setState(() {
                          screenshot = null;
                          screenshotName = null;
                        }),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
      ],
    ),
  );
}

class AttemptPanel extends StatelessWidget {
  const AttemptPanel({
    super.key,
    required this.attempt,
    required this.checked,
    required this.onTick,
  });
  final Attempt attempt;
  final Set<int> checked;
  final void Function(int step, bool done)? onTick;

  @override
  Widget build(BuildContext context) => Panel(
    padding: 0,
    child: AttemptDetails(
      attempt: attempt,
      checked: checked,
      onTick: onTick,
      primary: true,
    ),
  );
}

class AttemptDetails extends StatelessWidget {
  const AttemptDetails({
    super.key,
    required this.attempt,
    required this.checked,
    required this.onTick,
    this.primary = false,
  });
  final Attempt attempt;
  final Set<int> checked;
  final void Function(int step, bool done)? onTick;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final result = attempt.result;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (primary) ...[
            Text(
              'Attempt ${attempt.number}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
          ],
          if (attempt.status == 'running')
            const Text('The agent is working on this issue.'),
          if (attempt.feedback.isNotEmpty) ...[
            const Text(
              'Your observations',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            Text(attempt.feedback),
            const SizedBox(height: 12),
          ],
          if (attempt.failure case final failure?)
            Text(
              failure,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (result != null) ...[
            Tag(categoryLabel(result.category), highlighted: true),
            const SizedBox(height: 10),
            Text(result.summary),
            if (result.screenshotObservations.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text(
                'Screenshot findings',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(result.screenshotObservations),
            ],
            if (result.steps.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text(
                'Repair steps',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              for (var index = 0; index < result.steps.length; index++)
                CheckboxListTile(
                  value: checked.contains(index),
                  onChanged: onTick == null
                      ? null
                      : (done) => onTick!(index, done ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text('${index + 1}. ${result.steps[index]}'),
                ),
              const SizedBox(height: 14),
              const Text(
                'How to verify',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(result.verification),
              const SizedBox(height: 6),
              RepairActions(result),
            ],
          ],
          const SizedBox(height: 16),
          const Divider(),
          const Text(
            'Agent activity',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          for (final event in attempt.events)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.circle, size: 7, color: context.colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      event.message,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    MaterialLocalizations.of(context).formatTimeOfDay(
                      TimeOfDay.fromDateTime(event.at.toLocal()),
                    ),
                    style: TextStyle(
                      fontSize: 11,
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
