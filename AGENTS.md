# FixMate AI contributor guide

- Keep the Flutter Android client and FastAPI server runnable independently.
- Use one LangGraph agent. Support network, software and operating-system troubleshooting only. Each session may execute at most five diagnostic attempts.
- Verify Firebase ID tokens on the server. Read entitlements and scope all session reads and writes by authenticated UID. Keep Gemini credentials server-side.
- Use allowlisted, read-only diagnostic functions. Never execute user commands, contact arbitrary hosts, or control devices.
- Persist actual execution events. Keep screenshots out of Firestore and avoid logging tokens, credentials, and user input.
- Verify backend changes with pytest. Run Flutter analysis and widget tests for mobile changes. Document deployment settings and report which integration checks were run.
