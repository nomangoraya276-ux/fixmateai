import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The chosen appearance, remembered on this phone.
class ThemeController extends ValueNotifier<ThemeMode> {
  ThemeController([super.value = ThemeMode.system]);
  static const _key = 'theme_mode';

  static Future<ThemeController> load() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.getString(_key);
      return ThemeController(
        ThemeMode.values.asNameMap()[saved] ?? ThemeMode.system,
      );
    } on Object {
      return ThemeController();
    }
  }

  Future<void> choose(ThemeMode mode) async {
    value = mode;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_key, mode.name);
  }
}

class ThemeScope extends InheritedNotifier<ThemeController> {
  const ThemeScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeScope>()!.notifier!;
}

class ThemeMenu extends StatelessWidget {
  const ThemeMenu({super.key});

  static const labels = {
    ThemeMode.system: 'Follow system',
    ThemeMode.light: 'Light',
    ThemeMode.dark: 'Dark',
  };

  @override
  Widget build(BuildContext context) {
    final theme = ThemeScope.of(context);
    return PopupMenuButton<ThemeMode>(
      tooltip: 'Appearance',
      icon: const Icon(Icons.brightness_6_outlined),
      onSelected: theme.choose,
      itemBuilder: (_) => [
        for (final option in labels.entries)
          CheckedPopupMenuItem(
            value: option.key,
            checked: theme.value == option.key,
            child: Text(option.value),
          ),
      ],
    );
  }
}
