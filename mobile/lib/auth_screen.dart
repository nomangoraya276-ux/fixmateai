import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'ui.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key, required this.auth});
  final FirebaseAuth auth;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final email = TextEditingController();
  final password = TextEditingController();
  final form = GlobalKey<FormState>();
  bool signUp = false;
  bool busy = false;
  bool obscure = true;
  String? error;

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  String? validateEmail(String? value) {
    final text = value?.trim() ?? '';
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(text)) {
      return 'Enter a valid email address.';
    }
    return null;
  }

  Future<void> submit({bool reset = false}) async {
    if (busy) return;
    if (reset) {
      final validation = validateEmail(email.text);
      if (validation != null) {
        setState(() => error = validation);
        return;
      }
    } else if (!form.currentState!.validate()) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final address = email.text.trim();
      if (reset) {
        await widget.auth.sendPasswordResetEmail(email: address);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'If an account uses that address, a reset link will be sent.',
              ),
            ),
          );
        }
      } else if (signUp) {
        await widget.auth.createUserWithEmailAndPassword(
          email: address,
          password: password.text,
        );
      } else {
        await widget.auth.signInWithEmailAndPassword(
          email: address,
          password: password.text,
        );
      }
    } on FirebaseAuthException catch (failure) {
      if (!mounted) return;
      setState(
        () => error = switch (failure.code) {
          'invalid-credential' ||
          'user-not-found' ||
          'wrong-password' => 'Check your email and password.',
          'email-already-in-use' =>
            'That email already has an account. Sign in instead.',
          'weak-password' => 'Choose a stronger password.',
          'network-request-failed' =>
            'Check your internet connection and try again.',
          'too-many-requests' =>
            'Too many requests. Try again in a few minutes.',
          _ => 'Authentication could not complete. Try again.',
        },
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: PageColumn(
        children: [
          const SizedBox(height: 36),
          const Row(
            children: [
              BrandMark(),
              SizedBox(width: 12),
              Text(
                'FixMate AI',
                style: TextStyle(fontSize: 23, fontWeight: FontWeight.w800),
              ),
            ],
          ),
          const SizedBox(height: 30),
          Text(
            signUp ? 'Create your account' : 'Sign in',
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          Text(
            'Get help with network, software and operating system issues.',
            style: TextStyle(color: context.colors.onSurfaceVariant),
          ),
          const SizedBox(height: 22),
          Panel(
            child: Form(
              key: form,
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      controller: email,
                      enabled: !busy,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      autofillHints: const [AutofillHints.email],
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(labelText: 'Email'),
                      validator: validateEmail,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: password,
                      enabled: !busy,
                      obscureText: obscure,
                      autofillHints: [
                        signUp
                            ? AutofillHints.newPassword
                            : AutofillHints.password,
                      ],
                      decoration: InputDecoration(
                        labelText: 'Password',
                        suffixIcon: IconButton(
                          tooltip: obscure ? 'Show password' : 'Hide password',
                          onPressed: () => setState(() => obscure = !obscure),
                          icon: Icon(
                            obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Enter your password.';
                        }
                        if (signUp && value.length < 8) {
                          return 'Use at least 8 characters.';
                        }
                        return null;
                      },
                      onFieldSubmitted: (_) => submit(),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: busy ? null : () => submit(),
                      child: Text(
                        busy
                            ? 'Please wait…'
                            : signUp
                            ? 'Create account'
                            : 'Sign in',
                      ),
                    ),
                    if (!signUp)
                      TextButton(
                        onPressed: busy ? null : () => submit(reset: true),
                        child: const Text('Forgot password?'),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                    signUp = !signUp;
                    error = null;
                  }),
            child: Text(
              signUp
                  ? 'Already registered? Sign in'
                  : 'New to FixMate AI? Create an account',
            ),
          ),
        ],
      ),
    ),
  );
}
