import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'api.dart';

/// Opens the Android share sheet. Tests replace this.
Future<void> Function(ShareParams params) shareSheet = (params) async {
  await SharePlus.instance.share(params);
};

String repairText(DiagnosisResult result) => [
  'FixMate AI repair steps',
  '',
  for (var index = 0; index < result.steps.length; index++)
    '${index + 1}. ${result.steps[index]}',
  '',
  'How to verify: ${result.verification}',
].join('\n');

class RepairActions extends StatelessWidget {
  const RepairActions(this.result, {super.key});
  final DiagnosisResult result;

  Future<void> run(
    BuildContext context,
    Future<void> Function() action,
    String? done,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    String? message = done;
    try {
      await action();
    } on Object {
      message = 'That did not work. Try again.';
    }
    if (message != null) {
      messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    children: [
      TextButton.icon(
        onPressed: () => run(
          context,
          () => Clipboard.setData(ClipboardData(text: repairText(result))),
          'Repair steps copied.',
        ),
        icon: const Icon(Icons.copy, size: 18),
        label: const Text('Copy steps'),
      ),
      TextButton.icon(
        onPressed: () => run(
          context,
          () => shareSheet(ShareParams(text: repairText(result))),
          null,
        ),
        icon: const Icon(Icons.share, size: 18),
        label: const Text('Share steps'),
      ),
    ],
  );
}
