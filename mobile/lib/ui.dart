import 'package:flutter/material.dart';

const navy = Color(0xff142d3e);
const mint = Color(0xffc7f4dc);

extension ThemeColors on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
}

ThemeData fixMateTheme([Brightness brightness = Brightness.light]) {
  final dark = brightness == Brightness.dark;
  const teal = Color(0xff086a60);
  final canvas = Color(dark ? 0xff0e171e : 0xfff4f7f5);
  final ink = Color(dark ? 0xffe6eef1 : 0xff142535);
  final line = Color(dark ? 0xff2b3b45 : 0xffdee7e3);
  final scheme = ColorScheme.fromSeed(seedColor: teal, brightness: brightness)
      .copyWith(
        primary: dark ? const Color(0xff6fd6c2) : teal,
        onPrimary: dark ? const Color(0xff00332c) : Colors.white,
        surface: dark ? const Color(0xff16222b) : Colors.white,
        onSurface: ink,
        onSurfaceVariant: Color(dark ? 0xffa9bcc4 : 0xff50636c),
        outlineVariant: line,
        surfaceContainerLow: canvas,
        secondaryContainer: dark ? const Color(0xff17463f) : mint,
        onSecondaryContainer: ink,
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: canvas,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: canvas,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(13)),
      ),
    ),
  );
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = 18});
  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.surface,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: BorderSide(color: context.colors.outlineVariant),
    ),
    child: Padding(padding: EdgeInsets.all(padding), child: child),
  );
}

class PageColumn extends StatelessWidget {
  const PageColumn({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 660),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        children: children,
      ),
    ),
  );
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 45,
    height: 45,
    decoration: BoxDecoration(
      color: context.colors.secondaryContainer,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Icon(
      Icons.build_circle_outlined,
      color: context.colors.primary,
      size: 27,
    ),
  );
}

class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.highlighted = false});
  final String text;
  final bool highlighted;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: highlighted
          ? context.colors.secondaryContainer
          : context.colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: context.colors.primary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class OfflineView extends StatelessWidget {
  const OfflineView(
    this.message, {
    super.key,
    required this.retry,
    this.busy = false,
  });
  final String message;
  final VoidCallback retry;
  final bool busy;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        Icon(
          Icons.cloud_off_outlined,
          size: 72,
          color: context.colors.onSurfaceVariant,
        ),
        const SizedBox(height: 18),
        Text(
          "Can't reach FixMate AI",
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 8),
        Text(
          'Check your internet connection. Retrying does not use an attempt.',
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.onSurfaceVariant),
        ),
        const SizedBox(height: 22),
        FilledButton.icon(
          onPressed: busy ? null : retry,
          icon: const Icon(Icons.refresh),
          label: Text(busy ? 'Checking…' : 'Retry'),
        ),
      ],
    ),
  );
}

class ErrorPanel extends StatelessWidget {
  const ErrorPanel(this.message, {super.key, this.retry});
  final String message;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) => Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        if (retry != null)
          TextButton.icon(
            onPressed: retry,
            icon: const Icon(Icons.refresh),
            label: const Text('Try again'),
          ),
      ],
    ),
  );
}
