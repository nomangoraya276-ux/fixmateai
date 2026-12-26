import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'api.dart';
import 'auth_screen.dart';
import 'dashboard.dart';
import 'theme.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const endpoint = String.fromEnvironment('API_BASE_URL');
  const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  const appId = String.fromEnvironment('FIREBASE_APP_ID');
  const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
  const senderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  final baseUrl = Uri.tryParse(endpoint);
  final validUrl =
      baseUrl != null &&
      baseUrl.host.isNotEmpty &&
      baseUrl.userInfo.isEmpty &&
      !baseUrl.hasQuery &&
      !baseUrl.hasFragment &&
      (baseUrl.scheme == 'https' || (kDebugMode && baseUrl.scheme == 'http'));
  final configured = [
    apiKey,
    appId,
    projectId,
    senderId,
  ].every((value) => value.isNotEmpty);

  Widget home;
  if (!validUrl || !configured) {
    home = const SetupScreen(
      'Add the Firebase Android settings and backend URL to the build configuration.',
    );
  } else {
    try {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: apiKey,
          appId: appId,
          projectId: projectId,
          messagingSenderId: senderId,
        ),
      );
      home = AuthGate(baseUrl: baseUrl);
    } on Object {
      home = const SetupScreen(
        'Firebase could not initialize. Check the Android build configuration.',
      );
    }
  }
  runApp(FixMateApp(home: home, theme: await ThemeController.load()));
}

class FixMateApp extends StatefulWidget {
  const FixMateApp({super.key, required this.home, this.theme});
  final Widget home;
  final ThemeController? theme;

  @override
  State<FixMateApp> createState() => _FixMateAppState();
}

class _FixMateAppState extends State<FixMateApp> {
  late final theme = widget.theme ?? ThemeController();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: theme,
    builder: (context, mode, _) => MaterialApp(
      title: 'FixMate AI',
      debugShowCheckedModeBanner: false,
      theme: fixMateTheme(),
      darkTheme: fixMateTheme(Brightness.dark),
      themeMode: mode,
      builder: (context, child) => ThemeScope(controller: theme, child: child!),
      home: widget.home,
    ),
  );
}

class SetupScreen extends StatelessWidget {
  const SetupScreen(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('FixMate AI')),
    body: PageColumn(children: [ErrorPanel(message)]),
  );
}

class AuthGate extends StatelessWidget {
  const AuthGate({super.key, required this.baseUrl});
  final Uri baseUrl;

  @override
  Widget build(BuildContext context) {
    final firebase = FirebaseAuth.instance;
    return StreamBuilder<User?>(
      stream: firebase.authStateChanges(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return const SetupScreen('Firebase Authentication is unavailable.');
        }
        final user = snapshot.data;
        if (user == null) return AuthScreen(auth: firebase);
        return SignedIn(
          key: ValueKey(user.uid),
          user: user,
          baseUrl: baseUrl,
          signOut: firebase.signOut,
        );
      },
    );
  }
}

class SignedIn extends StatefulWidget {
  const SignedIn({
    super.key,
    required this.user,
    required this.baseUrl,
    required this.signOut,
  });
  final User user;
  final Uri baseUrl;
  final Future<void> Function() signOut;

  @override
  State<SignedIn> createState() => _SignedInState();
}

class _SignedInState extends State<SignedIn> {
  late final FixMateApi api = FixMateApi(
    widget.baseUrl,
    () => widget.user.getIdToken(),
  );

  @override
  void dispose() {
    api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dashboard(
    api: api,
    email: widget.user.email ?? '',
    signOut: widget.signOut,
  );
}
