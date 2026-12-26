import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'api.dart';
import 'share.dart';

/// The report as (heading, text) pairs, in reading order.
List<(String, String)> reportSections(TroubleshootingSession session) => [
  ('Problem', session.problem),
  ('Result', statusLabel(session.status)),
  if (session.resolutionFeedback.isNotEmpty)
    ('Notes on the fix', session.resolutionFeedback),
  for (final attempt in session.attempts) ...[
    ('Attempt ${attempt.number}', ''),
    if (attempt.feedback.isNotEmpty) ('Your feedback', attempt.feedback),
    if (attempt.failure case final failure?) ('Not completed', failure),
    if (attempt.result case final result?) ...[
      ('Category', categoryLabel(result.category)),
      ('Diagnosis', result.summary),
      if (result.screenshotObservations.isNotEmpty)
        ('Screenshot findings', result.screenshotObservations),
      if (result.steps.isNotEmpty)
        (
          'Repair steps',
          [
            for (var index = 0; index < result.steps.length; index++)
              '${index + 1}. ${result.steps[index]}',
          ].join('\n'),
        ),
      if (result.verification.isNotEmpty)
        ('How to verify', result.verification),
    ],
  ],
];

Future<Uint8List> buildReport(TroubleshootingSession session) async {
  Future<pw.Font> font(String name) async =>
      pw.Font.ttf(await rootBundle.load('assets/fonts/$name.ttf'));
  final document = pw.Document(
    theme: pw.ThemeData.withFont(
      base: await font('roboto-regular'),
      bold: await font('roboto-bold'),
    ),
  );
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      build: (_) => [
        pw.Header(level: 0, text: 'FixMate AI troubleshooting report'),
        for (final (heading, text) in reportSections(session)) ...[
          pw.SizedBox(height: 10),
          pw.Text(
            heading,
            style: pw.TextStyle(
              fontWeight: pw.FontWeight.bold,
              fontSize: text.isEmpty ? 15 : 11,
            ),
          ),
          if (text.isNotEmpty) pw.Paragraph(text: text),
        ],
      ],
    ),
  );
  return document.save();
}

Future<void> shareReport(TroubleshootingSession session) async {
  final bytes = await buildReport(session);
  await shareSheet(
    ShareParams(
      files: [XFile.fromData(bytes, mimeType: 'application/pdf')],
      fileNameOverrides: ['fixmate-report.pdf'],
    ),
  );
}
