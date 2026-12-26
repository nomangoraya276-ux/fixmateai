# FixMate AI

FixMate AI diagnoses network, software, and operating system issues and suggests repair steps users can verify on their devices. The Android dashboard includes diagnosis, history, and plan views. Free accounts can troubleshoot with text. Premium and complimentary evaluator accounts can also attach screenshots.

## Features

- Quick-start templates for common problems, and optional voice input that can be edited before sending.
- Step checklist on each diagnosis. Ticks are saved with the session.
- History search, plus filters by category (from the latest diagnosis) and by resolved or unresolved. Both cover every page.
- Delete a session after confirmation.
- Copy or share the repair steps, or share a PDF report of the whole session. The report font covers Latin, Greek and Cyrillic text, not Arabic or Urdu script.
- An offline screen with Retry. Retry only reads from the server, so it never uses an attempt.
- Light and dark appearance that follows the system, with a manual override.

Voice input needs microphone permission and uses the phone's speech service, which may send audio to its provider.

## API

Every `/v1` route needs a Firebase ID token and only reaches the signed-in user's data.

| Route | Purpose |
| --- | --- |
| `GET /v1/me` | Access tier |
| `GET /v1/sessions` | History, 30 per page |
| `POST /v1/sessions/search` | History search and filters. A body keeps search text out of request URLs |
| `PUT`, `GET`, `DELETE /v1/sessions/{id}` | Create, read or delete a session |
| `PUT /v1/sessions/{id}/attempts/{number}` | Run an attempt |
| `PUT .../attempts/{number}/resolution` | Mark resolved |
| `PUT .../attempts/{number}/checklist` | Save ticked steps |

## How it works

Flutter signs users in with Firebase Authentication and sends their ID tokens to FastAPI. The API stores sessions and access tiers in Firestore. One LangGraph agent calls Gemini to classify each issue and select a local evidence tool when useful. The selected tool looks up known error codes in the supplied text or screenshot observations. Gemini uses the tool output, previous attempts, and user feedback to draft repair steps. The app polls for persisted activity generated as the agent executes.

Each session supports up to five attempts. Firestore transactions reserve attempts and handle duplicate requests across backend instances. An interrupted or failed execution uses its reserved attempt. Users can reopen sessions from history and mark a diagnosis resolved. The API holds screenshot bytes in memory during the attempt, sends them to Gemini for analysis, and saves the extracted observations with the session.

## Run locally

1. Create a Firebase project. Enable Email/Password in Authentication, create the default Firestore database, and register Android application ID `com.fixmateai.fixmate_ai`. Use a dedicated project because the provided Firestore rules deny direct client access to every collection. Deploy them with `firebase deploy --only firestore:rules --project YOUR_PROJECT_ID` from the repository root. [Firebase Authentication for Flutter](https://firebase.google.com/docs/auth/flutter/start)
2. Supply Application Default Credentials for an authorized Firebase administrator. For local development, use your organization’s ADC setup or point `GOOGLE_APPLICATION_CREDENTIALS` at a service account file stored outside the checkout. Copy `backend/.env.example` to `backend/.env` and fill in `FIREBASE_PROJECT_ID` and `GEMINI_API_KEY`. Change `GEMINI_MODEL` if your project uses a different Gemini model that supports images and structured responses. [Firebase Admin credentials](https://firebase.google.com/docs/admin/setup/) · [Gemini model reference](https://ai.google.dev/gemini-api/docs/models)
3. From the project root in PowerShell, start FastAPI with Python 3.14.

   ```powershell
   Set-Location backend
   python -m venv .venv
   .\.venv\Scripts\python.exe -m pip install -r requirements-dev.txt
   .\.venv\Scripts\python.exe -m uvicorn app.main:app --host 0.0.0.0 --port 8080
   ```

   The health endpoint is `http://localhost:8080/health` and interactive API documentation is at `http://localhost:8080/docs`.

4. Copy `mobile/dart_defines.example.json` to `mobile/dart_defines.json`. From the Android Firebase app configuration, set `FIREBASE_API_KEY` from `current_key`, `FIREBASE_APP_ID` from `mobilesdk_app_id`, `FIREBASE_PROJECT_ID` from `project_id`, and `FIREBASE_MESSAGING_SENDER_ID` from `project_number`. These values identify the Firebase Android client. The Gemini API key and admin credentials belong only on the backend. For the standard Android emulator, set `API_BASE_URL` to `http://10.0.2.2:8080`. Release builds require HTTPS.
5. From `mobile/`, start Flutter with the configuration for your project.

   ```powershell
   flutter pub get
   flutter run --dart-define-from-file=dart_defines.json
   ```

## Complimentary evaluator and Premium access

Run these commands from `backend/` with credentials that can manage Firebase Authentication users and write Firestore. Use your teacher’s email address and share the password through a private channel. The creation command prompts for a password without echoing it.

```powershell
.\.venv\Scripts\python.exe manage_access.py create-evaluator "teacher@example.edu"
.\.venv\Scripts\python.exe manage_access.py set-access "existing-teacher@example.edu" --tier evaluator
.\.venv\Scripts\python.exe manage_access.py set-access "customer@example.com" --tier premium
.\.venv\Scripts\python.exe manage_access.py set-access "customer@example.com" --tier free
```

Use `set-access` for an existing account or to finish setting the tier if Firebase created the account before a Firestore write failed. The mobile Plan tab shows the assigned tier after refresh. The backend checks the entitlement again each time a screenshot is submitted.

## University demo on a physical Android phone

The debug demo APK connects to FastAPI on your computer through USB. Keep the backend running and both devices online during the demo so they can reach Firebase and Gemini.

1. From the project root, open PowerShell and start the backend.

   ```powershell
   Set-Location backend
   .\.venv\Scripts\python.exe -m uvicorn app.main:app --host 127.0.0.1 --port 8080 --no-access-log
   ```

2. Enable **Developer options** and **USB debugging** on your phone. Connect it with a USB data cable and accept the debugging prompt. In a second PowerShell terminal at the project root, run these commands. Check that `adb devices` lists your phone as `device`. [Android Debug Bridge](https://developer.android.com/tools/adb)

   ```powershell
   adb devices
   adb -d install -r ".\mobile\build\app\outputs\flutter-apk\fixmate-ai-demo-debug.apk"
   adb -d reverse tcp:8080 tcp:8080
   ```

3. Open **FixMate AI** and create a demo login or sign in. For Premium screenshot analysis, run `.\.venv\Scripts\python.exe manage_access.py set-access "your-demo-email@example.com" --tier premium` from `backend/`, using the email on the registered account. Refresh the app before attaching a screenshot. Reapply the USB port mapping after reconnecting the cable.

To rebuild the demo APK, use `mobile/dart_defines.phone.json` with the Firebase client settings and `API_BASE_URL` set to `http://127.0.0.1:8080`. Run these commands from `mobile/`. Flutter signs the APK with the local Android debug key.

```powershell
flutter build apk --debug --dart-define-from-file=dart_defines.phone.json
Copy-Item .\build\app\outputs\flutter-apk\app-debug.apk .\build\app\outputs\flutter-apk\fixmate-ai-demo-debug.apk
```

## Deploy FastAPI to Cloud Run

1. Enable billing and the Cloud Run, Cloud Build, Artifact Registry, and Secret Manager APIs. Create a dedicated runtime service account in the Firebase project. Grant it `roles/datastore.user` for Firestore and `roles/firebaseauth.viewer` so the server can check whether tokens were revoked and accounts disabled.
2. Create a Secret Manager secret named `fixmate-gemini-api-key` containing the Gemini key. Grant the runtime service account `roles/secretmanager.secretAccessor` on that secret. Use the numeric version of the secret in the deployment command. [Cloud Run secrets](https://cloud.google.com/run/docs/configuring/services/secrets)
3. From the repository root, substitute the project ID and a region near your Firestore database, then deploy using a Google Cloud account authorized to deploy from source.

   ```powershell
   $FixMateProject = "YOUR_FIREBASE_PROJECT_ID"
   $FixMateRegion = "YOUR_CLOUD_RUN_REGION"
   gcloud run deploy fixmate-ai --source backend --project $FixMateProject --region $FixMateRegion --service-account "fixmate-api@$FixMateProject.iam.gserviceaccount.com" --set-env-vars "FIREBASE_PROJECT_ID=$FixMateProject" --set-secrets "GEMINI_API_KEY=fixmate-gemini-api-key:1" --allow-unauthenticated --timeout 180s --memory 1Gi --concurrency 8 --max-instances 3
   ```

   Cloud Run accepts HTTPS requests from the mobile client. The application requires a Firebase bearer token for each `/v1` route. Check `/health` on the deployed URL, then use the URL as `API_BASE_URL`. [Cloud Run source deployments](https://cloud.google.com/run/docs/deploying-source-code)

## Deploy FastAPI free on Render

[Render's free web service](https://render.com/docs/free) runs the same Dockerfile. It sleeps after 15 minutes without traffic and takes about a minute to wake, so open the app a little before a demo.

1. Sign in to Render with GitHub, then choose **New > Web Service** and this repository.
2. Set **Root Directory** to `backend`, **Language** to Docker, **Instance Type** to Free and **Health Check Path** to `/health`.
3. Add these environment variables in Render. Never commit their values.

   | Name | Value |
   | --- | --- |
   | `FIREBASE_PROJECT_ID` | Your Firebase project ID |
   | `GEMINI_API_KEY` | Your Gemini key |
   | `GEMINI_MODEL` | `gemini-3.1-flash-lite` |
   | `FIREBASE_SERVICE_ACCOUNT` | The whole contents of the service account JSON file |

4. Use the service's `https://….onrender.com` address as `API_BASE_URL`.

## Generate a signed release APK

From `mobile/android/`, generate a release key with Java's `keytool` and copy `key.properties.example` to `key.properties`. Fill the properties with the credentials for your keystore. Set `storeFile` to a path relative to the properties file or an absolute path. Use forward slashes for an absolute Windows path. Keep the key and passwords private and backed up. [Flutter Android release guide](https://docs.flutter.dev/deployment/android)

```powershell
keytool -genkeypair -v -keystore fixmate-release.jks -storetype JKS -alias fixmate -keyalg RSA -keysize 2048 -validity 10000
```

Set `API_BASE_URL` in `mobile/dart_defines.json` to the deployed HTTPS URL and build from `mobile/`.

```powershell
flutter build apk --release --dart-define-from-file=dart_defines.json
```

The APK is at `mobile/build/app/outputs/flutter-apk/app-release.apk`. Verify the certificate with the Android SDK’s `apksigner verify --print-certs` command before distributing the APK.

## Verification

```powershell
# From backend/
.\.venv\Scripts\python.exe -m pytest -q

# From mobile/
flutter analyze
flutter test
```

To verify Firebase ID tokens, Firestore rules, and transaction contention against the local emulators, run this from the project root after installing the backend test dependencies and Firebase CLI.

```powershell
firebase emulators:exec --only auth,firestore --project demo-fixmate 'cd backend && .venv\Scripts\python.exe -m pytest -q tests\test_firebase_emulator.py'
```

With Firebase and Gemini configured, run a live smoke test on Android. Sign up as a free user, diagnose a text problem, submit feedback for a second attempt, and reopen it from History. Try to attach a screenshot as Free, then sign in as the evaluator and run the same issue with a screenshot. Check for the screenshot findings and agent activity. To verify the attempt limit, continue an unresolved test session through attempt five.
