# Gendac Biometric Integration — Technical Specification

**Document version:** 1.0  
**Date:** December 2026  
**Author:** MTL RLMS Development Team  
**Status:** In Progress — real biometric scan pending Gendac implementation  

---

## Table of Contents

1. [Purpose and Scope](#1-purpose-and-scope)
2. [System Overview](#2-system-overview)
3. [Architecture](#3-architecture)
4. [Package and Application Identity](#4-package-and-application-identity)
5. [Intent Contract](#5-intent-contract)
6. [Session Verification Contract](#6-session-verification-contract)
7. [Android Configuration](#7-android-configuration)
8. [Flutter Architecture](#8-flutter-architecture)
9. [Data Flows](#9-data-flows)
10. [Database Schema](#10-database-schema)
11. [API Endpoints](#11-api-endpoints)
12. [Security](#12-security)
13. [Error Handling](#13-error-handling)
14. [Build and Configuration](#14-build-and-configuration)
15. [Known Limitations and Pending Items](#15-known-limitations-and-pending-items)
16. [Glossary](#16-glossary)

---

## 1. Purpose and Scope

### 1.1 Purpose

This document specifies the design and implementation of the biometric clock-in integration between the **MTL RLMS mobile app** and the **Gendac biometric scanning app**. It is intended for:

- Developers maintaining or extending either application
- The Gendac development team implementing the real biometric scan
- Technical reviewers and project managers assessing the integration

### 1.2 Scope

This specification covers:

- Android inter-process communication (IPC) between the two apps using Android intents
- The biometric clock-in and sync flows on the MTL RLMS side
- The session verification endpoint that the Gendac API uses to validate MTL sessions
- The `GendacBiometricPage` UI and its clocking logic
- Build configuration changes required to support the integration

This specification does **not** cover:

- The internal implementation of the Gendac app's biometric engine
- The Gendac server API (beyond the session verification call)
- The MTL RLMS web portal

---

## 2. System Overview

### 2.1 Participants

| Name | Description | Package ID |
|---|---|---|
| **MTL RLMS** | Existing Flutter-based learner management app | `com.example.rlmss` |
| **Gendac RLMS** | New MAUI-based biometric scanning app | `za.co.mtl.rlms` |
| **MTL API** | PHP backend serving the MTL RLMS app | `http://192.168.0.62/rlmsv1-main/rlmsv1-main/mobile` (local) |
| **Gendac API** | Backend server used by the Gendac app | Managed by Gendac |

### 2.2 Relationship

The two apps run on the **same Android device**. They communicate through Android intents — a standard Android mechanism for passing data between applications. Neither app calls the other's API directly for the clock-in flow; all communication happens through intents on the device.

```
┌─────────────────────┐         Android Intents          ┌─────────────────────┐
│    MTL RLMS App     │ ──────────────────────────────► │   Gendac RLMS App   │
│  com.example.rlmss  │ ◄────────────────────────────── │  za.co.mtl.rlms     │
└─────────────────────┘                                   └─────────────────────┘
          │                                                         │
          │ HTTPS                                                   │ HTTPS
          ▼                                                         ▼
┌─────────────────────┐                                   ┌─────────────────────┐
│      MTL API        │ ◄──── POST /verify_session ──── │    Gendac API       │
│   (PHP / MySQL)     │                                   │                     │
└─────────────────────┘                                   └─────────────────────┘
```

---

## 3. Architecture

### 3.1 Communication Pattern

All clock-in and sync communication uses **Android intents** (not HTTP between the apps):

| Flow | Mechanism | Initiator |
|---|---|---|
| Sync request | Broadcast intent | MTL RLMS |
| Sync result | Broadcast intent | Gendac RLMS |
| Clock-in request | Activity intent (`startActivity`) | MTL RLMS |
| Clock-in result | Activity intent (`startActivity`) | Gendac RLMS |

Broadcast intents (sync) run in the background — the Gendac app does not come to the foreground.  
Activity intents (clock-in) bring the Gendac app to the foreground so the user can present their face or fingerprint.

### 3.2 Key Components — MTL RLMS Side

| Component | File | Responsibility |
|---|---|---|
| `GendacBridge` | `GendacBridge.kt` | Kotlin singleton; owns all intent sending and receiving; exposes a Flutter MethodChannel |
| `GendacResultReceiver` | `GendacResultReceiver.kt` | Android `BroadcastReceiver`; receives `SYNC_RESULT` from Gendac |
| `MainActivity` | `MainActivity.kt` | Hosts the Flutter engine; handles incoming `CLOCK_IN_RESULT` intents via `onNewIntent` |
| `GendacBridge` (Dart) | `lib/services/gendac_bridge.dart` | Dart wrapper; exposes `sendSync`, `sendClockIn`, and session helpers to the Flutter UI |
| `GendacBiometricPage` | `lib/gendac_biometric_page.dart` | Full-page learner list with per-learner clock-in/out buttons and sync menu |

### 3.3 Key Components — Gendac RLMS Side

| Component | File | Responsibility |
|---|---|---|
| `SyncBroadcastReceiver` | Android/SyncBroadcastReceiver.cs | Receives `SYNC` broadcast; queues sync work via WorkManager |
| `MainActivity` | Android/MainActivity.cs | Receives `CLOCK_IN` activity intent; navigates to scan page |
| `IntentSender` | Android/IntentSender.cs | Sends `CLOCK_IN_RESULT` and `SYNC_RESULT` back to MTL RLMS |
| `ClockInIntentTest` | Pages/Admin/ClockInIntentTest.razor | Current test page standing in for the real biometric scan |

---

## 4. Package and Application Identity

| Property | MTL RLMS | Gendac RLMS |
|---|---|---|
| Package ID | `com.example.rlmss` | `za.co.mtl.rlms` |
| Main activity | `com.example.rlmss.MainActivity` | `crc64b942cc8baf27bdd4.MainActivity` |
| Launch mode | `singleTask` | `singleTask` |
| Min SDK | 24 (Android 7.0) | — |
| Framework | Flutter 3.47.2 | .NET MAUI / Blazor Hybrid |

---

## 5. Intent Contract

This section is derived from `IntentContractDefinition.md` supplied by Gendac.

### 5.1 Conventions

- All JSON property names are **camelCase**
- Enum values are sent as **text strings**, not numbers (`"Learner"` not `0`)
- A property that may be absent is shown as `null` in examples
- The JSON payload is passed in a string extra named `"payload"`

### 5.2 Intent Actions

| Action | Direction | Mechanism |
|---|---|---|
| `za.co.mtl.rlms.action.SYNC` | MTL → Gendac | `sendBroadcast` |
| `za.co.mtl.rlms.action.CLOCK_IN` | MTL → Gendac | `startActivity` |
| `com.example.rlmss.action.SYNC_RESULT` | Gendac → MTL | `sendBroadcast` |
| `com.example.rlmss.action.CLOCK_IN_RESULT` | Gendac → MTL | `startActivity` |

### 5.3 Data Shapes

#### Person (shared object)

```json
{
  "idNumber": "string",
  "name": "string",
  "surname": "string",
  "personType": "Learner | Facilitator"
}
```

#### SyncRequest — MTL → Gendac

Sent when the facilitator taps the **Sync** button. Tells the Gendac app which people's biometric templates to fetch from its server.

```json
{
  "sessionId": "string",
  "people": [
    { "idNumber": "9001015009087", "name": "Thabo", "surname": "Mokoena", "personType": "Facilitator" },
    { "idNumber": "0105110985089", "name": "Cebile", "surname": "Zondi",   "personType": "Learner" }
  ]
}
```

#### SyncResult — Gendac → MTL

```json
{ "success": true,  "reason": null }
{ "success": false, "reason": "Could not reach the biometric server." }
```

#### ClockInRequest — MTL → Gendac

Sent when the facilitator initiates a biometric scan for a learner.

```json
{
  "sessionId": "string",
  "requestType": "ClockIn | ClockOut | RandomClock | EquipmentAcknowledgement",
  "person": {
    "idNumber": "0105110985089",
    "name": "Cebile",
    "surname": "Zondi",
    "personType": "Learner"
  },
  "screen": "clock_in:134"
}
```

The `screen` field is an opaque string the Gendac app echoes back unchanged, allowing the MTL app to navigate to the correct page after receiving the result.

#### ClockInResult — Gendac → MTL

```json
{ "requestType": "ClockIn", "idNumber": "0105110985089", "success": true,  "reason": null,                              "screen": "clock_in:134" }
{ "requestType": "ClockIn", "idNumber": "0105110985089", "success": false, "reason": "Face did not match registered template.", "screen": "clock_in:134" }
```

### 5.4 Request Types

| Value | Meaning |
|---|---|
| `ClockIn` | Record the learner's arrival for the day |
| `ClockOut` | Record the learner's departure |
| `RandomClock` | Random attendance check during the class |
| `EquipmentAcknowledgement` | Learner acknowledges receipt of equipment |

---

## 6. Session Verification Contract

This section is derived from `SessionVerificationContract.md` supplied by Gendac.

### 6.1 Purpose

The Gendac API does not have its own login. When it receives a request with a session ID (from the `ClockInRequest.sessionId` field), it verifies the session by calling the MTL API's Verify Session endpoint.

### 6.2 Endpoint

```
POST {MTL API base URL}/mobile/verify_session.php
Content-Type: application/json
X-Api-Key: {shared secret}
```

**Local development URL:**  
`POST http://192.168.0.62/rlmsv1-main/rlmsv1-main/mobile/verify_session.php`

**Production URL:**  
`POST https://rlms.rlms.co.za/mobile/verify_session.php`

### 6.3 Request Body

```json
{ "sessionId": "string" }
```

Returns `400 Bad Request` if `sessionId` is missing or empty.

### 6.4 Response

**Valid session (200 OK):**
```json
{
  "sessionId": "A1B2C3D4E5F6",
  "isValid": true,
  "expiresAt": "2026-12-15T10:56:59",
  "person": {
    "idNumber": "9001015009087",
    "name": "Thabo",
    "surname": "Mokoena",
    "email": "thabo.mokoena@example.com",
    "role": "Facilitator"
  }
}
```

**Invalid / expired session (200 OK):**
```json
{
  "sessionId": "A1B2C3D4E5F6",
  "isValid": false,
  "expiresAt": null,
  "person": null
}
```

**Wrong or missing API key (401 Unauthorized):**
```json
{ "error": "Unauthorized" }
```

### 6.5 Role Mapping

The MTL RLMS `user_role` values are mapped to the Gendac `role` enum as follows:

| MTL role | Gendac role |
|---|---|
| `facilitator` | `Facilitator` |
| `assessor`, `arpl_assessor` | `Assessor` |
| `moderator`, `arpl_moderator` | `Moderator` |
| `learner` | `Learner` |
| All other roles | `Facilitator` (default) |

### 6.6 Token Lookup

The MTL RLMS login endpoint (`mobile/login.php`) stores tokens as `SHA-256(raw_token)` in the `auth_tokens` table. The verify session endpoint hashes the incoming `sessionId` the same way before querying the database:

```php
$token_hash = hash('sha256', $session_id);
// Query: SELECT ... FROM auth_tokens WHERE token_hash = ? AND expires_at > NOW() AND revoked_at IS NULL
```

### 6.7 Caching Behaviour

Per the contract, the Gendac API caches a valid session for up to 5 minutes (or until `expiresAt` if sooner) and does not call Verify Session on every request. If a user logs out in MTL RLMS, the Gendac API may still accept their session for up to 5 minutes.

---

## 7. Android Configuration

### 7.1 AndroidManifest.xml — MTL RLMS

#### MainActivity launch mode

```xml
<activity
    android:name="com.example.rlmss.MainActivity"
    android:exported="true"
    android:launchMode="singleTask"
    android:taskAffinity="com.example.rlmss"
    ... >
```

**Why `singleTask`:** When the Gendac app sends `CLOCK_IN_RESULT` via `startActivity` without `FLAG_ACTIVITY_NEW_TASK`, Android's default behaviour is to launch the target activity inside the calling app's task. The MTL Flutter engine is bound to its own task and crashes if instantiated inside a foreign task. `singleTask` guarantees Android always routes the intent to the existing MTL task via `onNewIntent`, regardless of which task initiated the call.

#### Intent filters on MainActivity

```xml
<!-- Standard launcher -->
<intent-filter>
    <action android:name="android.intent.action.MAIN" />
    <category android:name="android.intent.category.LAUNCHER" />
</intent-filter>

<!-- Receives ClockInResult from Gendac -->
<intent-filter>
    <action android:name="com.example.rlmss.action.CLOCK_IN_RESULT" />
    <category android:name="android.intent.category.DEFAULT" />
</intent-filter>
```

#### GendacResultReceiver

```xml
<receiver
    android:name="com.example.rlmss.GendacResultReceiver"
    android:exported="true">
    <intent-filter>
        <action android:name="com.example.rlmss.action.SYNC_RESULT" />
    </intent-filter>
</receiver>
```

#### Package visibility (Android 11+)

```xml
<queries>
    <package android:name="za.co.mtl.rlms" />
</queries>
```

Required on Android 11+ so the MTL app can resolve intents targeting the Gendac app.

### 7.2 Intent Flags — Outgoing Clock-In

```kotlin
intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
```

`FLAG_ACTIVITY_SINGLE_TOP` ensures that if the Gendac app is already the foreground activity, the new intent is delivered via `onNewIntent` with its extras intact, rather than creating a new task that might drop the extras.

---

## 8. Flutter Architecture

### 8.1 GendacBridge Dart Service (`lib/services/gendac_bridge.dart`)

The Dart-side bridge wraps the Kotlin `MethodChannel`. All calls are `async` and return typed results.

#### Method Channel

Channel name: `com.example.rlmss/gendac`

| Dart method | Channel method | Returns |
|---|---|---|
| `isGendacInstalled()` | `isGendacInstalled` | `bool` |
| `sendSync(sessionId, people)` | `sendSync` | `Future<GendacSyncResult>` |
| `sendClockIn(sessionId, requestType, person)` | `sendClockIn` | `Future<GendacClockInResult>` |
| `consumePendingClockInResult()` | `consumePendingClockInResult` | `Future<GendacClockInResult?>` |
| `currentSessionId()` | — | reads `SharedPreferences['auth_token']` |
| `currentClassId()` | — | reads `SharedPreferences['class_id']` |
| `currentFacilitatorId()` | — | reads `SharedPreferences['facilitator_id']` |

#### Pending result pattern

When `sendClockIn` is called, the Kotlin side holds a `MethodChannel.Result` reference (`pendingClockIn`). When `CLOCK_IN_RESULT` arrives via `handleIncomingIntent`, it completes the pending result. If the app was killed mid-scan, the result is stored in `SharedPreferences` and retrieved on next launch via `consumePendingClockInResult`.

### 8.2 GendacBiometricPage (`lib/gendac_biometric_page.dart`)

A `StatefulWidget` that shows all learners for the current class with per-row action buttons.

#### State

| Variable | Type | Purpose |
|---|---|---|
| `_clockInTimes` | `Map<String, String>` | Learner ID → clock-in time (HH:mm:ss) |
| `_clockOutTimes` | `Map<String, String>` | Learner ID → clock-out time |
| `_scanning` | `Map<String, bool>` | Learner ID → scan in-flight flag |
| `_scanFailures` | `Map<String, String>` | Learner ID → last failure reason |
| `_pendingScanLearnerId` | `String?` | ID of learner currently being scanned |
| `_isConnected` | `bool` | Online/offline status |

#### Button state machine per learner

```
No ID number         → Warning icon (cannot scan)
Not enrolled         → [Enroll & Clock In] (orange)
Enrolled, not in     → [Clock In] (green)
Last scan failed     → [Retry] (red)
Clocked in           → ✓ In HH:mm:ss chip + [Clock Out] (blue)
Clocked out          → ✓ Out HH:mm:ss chip (done)
```

#### Lifecycle observer

The page implements `WidgetsBindingObserver`. When `AppLifecycleState.resumed` fires while `_pendingScanLearnerId` is set, it waits 1 second for the intent result. If none arrives (Gendac crashed or the user pressed Back), it marks the scan as cancelled with a friendly message and shows a Retry button.

### 8.3 Session Context Saved at Login

`lib/main.dart` saves the following to `SharedPreferences` on every successful login:

| Key | Value |
|---|---|
| `auth_token` | Raw token (session ID) |
| `class_id` | The facilitator's assigned class ID |
| `facilitator_id` | The facilitator's ID |
| `user_role` | The facilitator's role string |

This allows any page to access the user context without threading it through widget constructors.

---

## 9. Data Flows

### 9.1 Biometric Sync Flow

```
Facilitator taps [Sync] on MTL RLMS
  │
  ├─ Check Gendac is installed
  ├─ Read auth_token from SharedPreferences (= sessionId)
  ├─ Load facilitator details from local SQLite (f_IDNumber, name)
  ├─ Build GendacPerson list: facilitator + all class learners with ID numbers
  ├─ Show confirmation dialog with counts (total / will sync / skipped)
  │
  └─ GendacBridge.sendSync(sessionId, people)
       │
       └─ GendacBridge.kt → sendBroadcast(za.co.mtl.rlms.action.SYNC, payload)
            │
            └─ [Gendac SyncBroadcastReceiver receives it]
                 │
                 └─ [Gendac fetches faceprints from its server]
                      │
                      └─ sendBroadcast(com.example.rlmss.action.SYNC_RESULT)
                           │
                           └─ GendacResultReceiver.onReceive()
                                │
                                └─ GendacBridge.completeSyncResult()
                                     │
                                     └─ pendingSync.success(json) → Dart Future completes
                                          │
                                          └─ Show success/failure snackbar
```

### 9.2 Biometric Clock-In Flow

```
Facilitator taps [Clock In] on a learner row
  │
  ├─ Check learner has an ID number
  ├─ Set _scanning[learnerId] = true (spinner appears)
  ├─ Read auth_token, build ClockInRequest JSON
  │
  └─ GendacBridge.sendClockIn(sessionId, requestType, person, screen)
       │
       └─ GendacBridge.kt → startActivity(za.co.mtl.rlms.action.CLOCK_IN)
            │
            └─ [Gendac MainActivity.onNewIntent receives CLOCK_IN]
                 │
                 └─ [Gendac navigates to ClockInIntentTest / real scan page]
                      │
                      ├─ [User presents face / fingerprint]
                      │
                      └─ IntentSender.SendClockInResult(success/failure)
                           │
                           └─ startActivity(com.example.rlmss.action.CLOCK_IN_RESULT)
                                │
                                └─ [singleTask routes to existing MTL task]
                                     │
                                     └─ MainActivity.onNewIntent()
                                          │
                                          └─ GendacBridge.handleIncomingIntent()
                                               │
                                               └─ pendingClockIn.success(json)
                                                    │
                                                    ├─ result.success → _saveClockIn()
                                                    │    ├─ INSERT into learner_clocking (SQLite)
                                                    │    ├─ Show ✓ In HH:mm:ss chip
                                                    │    └─ syncSingleClockIn() → server
                                                    │
                                                    └─ result.failure → show failure dialog + Retry
```

### 9.3 Clocking Sync Flow (from biometric page menu)

```
Facilitator taps [⋮] → [Sync Clocking]
  │
  ├─ Query learner_clocking WHERE synced=0 AND ClassID=widget.classID
  ├─ For each unsynced record:
  │    ├─ POST to /clocking/clockin.php (syncSingleClockIn)
  │    └─ On success: UPDATE learner_clocking SET synced=1
  │
  ├─ SyncService.syncClassClockingFromServer(classID)
  │    └─ GET /clocking/sync_learner_clocking.php?classID=...&clock_date=today
  │         └─ Merge server records into local SQLite
  │
  └─ _loadTodayClocking() → refresh UI
```

---

## 10. Database Schema

### 10.1 `learner_clocking` (SQLite — local device)

| Column | Type | Description |
|---|---|---|
| `clocking_id` | INTEGER PK | Auto-increment |
| `LearnerID` | INTEGER | References `learnerdetails.LearnerID` |
| `ClassID` | INTEGER | The class this record belongs to |
| `clock_date` | DATE | Date in `yyyy-MM-dd` format (SAST) |
| `clock_in_time` | TIME | `HH:mm:ss` |
| `clock_out_time` | TIME | `HH:mm:ss`, nullable |
| `clocking_type` | TEXT | `'standard'` or `'gendac_biometric'` |
| `synced` | INTEGER | `0` = unsynced, `1` = synced to server |
| `user_latitude` | TEXT | GPS latitude at time of clocking |
| `user_longitude` | TEXT | GPS longitude |
| `user_accuracy` | TEXT | GPS accuracy in metres |
| `latitude` | REAL | Duplicate of user_latitude as REAL |
| `longitude` | REAL | Duplicate as REAL |
| `gps_accuracy` | REAL | Duplicate as REAL |

### 10.2 `auth_tokens` (MySQL — server)

| Column | Type | Description |
|---|---|---|
| `user_id` | VARCHAR | Facilitator ID or learner ID |
| `user_role` | VARCHAR | Role string |
| `token_hash` | VARCHAR | `SHA-256(raw_token)` |
| `expires_at` | DATETIME | Token expiry |
| `revoked_at` | DATETIME | Set when token is revoked; NULL if active |

### 10.3 `learnerdetails` (SQLite — local device, relevant columns)

| Column | Description |
|---|---|
| `LearnerID` | Primary key |
| `idNumber` | SA ID number — **note:** server sends as `IDNumber` (uppercase); all three sync paths now normalise this |
| `futronic_left_template` | Biometric template — non-empty means learner is enrolled |
| `futronic_right_template` | — |
| `sourceafis_template` | — |
| `zkteco_left_template` | — |
| `zkteco_right_template` | — |

---

## 11. API Endpoints

### 11.1 MTL API — Mobile Endpoints (base: `/mobile/`)

| Endpoint | Method | Purpose |
|---|---|---|
| `login.php` | POST | Authenticate facilitator; returns `auth_token` |
| `verify_session.php` | POST | Verify session for Gendac API (see §6) |
| `sync_learners_by_class.php` | GET | Pull learner data for a class |
| `get_learners.php` | GET | Fallback learner fetch |
| `clocking/clockin.php` | POST | Record a clock-in on the server |
| `clocking/clockout.php` | POST | Record a clock-out |
| `clocking/sync_learner_clocking.php` | GET | Pull today's clocking records for a class |
| `revoke_token.php` | POST | Revoke an auth token on logout |

### 11.2 Clock-In Payload (to `clocking/clockin.php`)

```
learnerId     = learner's LearnerID
clock_in      = "1"
classID       = class ID string
user_latitude = GPS latitude
user_longitude= GPS longitude
user_accuracy = GPS accuracy
fingerprint_verified = "true"
request_source= "mobile_app"
sync_request  = "true"
```

---

## 12. Security

### 12.1 Session Token

- Tokens are generated as 64-character hex strings (`bin2hex(random_bytes(32))`)
- Stored on the server as `SHA-256(token)` — the raw token is never stored server-side
- Token expiry: 7 days (168 hours) from creation
- On new login, all previous tokens for the user are revoked

### 12.2 Verify Session API Key

- A shared secret agreed between MTL and Gendac
- Sent in every request as `X-Api-Key` header
- Stored on the MTL server as an environment variable (`GENDAC_API_KEY`) or in a PHP config file **outside the web root**
- Neither side logs the key value
- The key does not expire; it must be replaced only if compromised

### 12.3 Intent Security

- All intents targeting the Gendac app set `intent.setPackage("za.co.mtl.rlms")` — explicit package prevents other apps from intercepting them
- The `GendacResultReceiver` is `exported="true"` (required to receive broadcasts from another app) but only acts on the exact action `com.example.rlmss.action.SYNC_RESULT`
- No sensitive personal data beyond name and ID number is passed through intents

---

## 13. Error Handling

### 13.1 Scan Cancelled (Gendac Closed Without Result)

The `GendacBiometricPage` implements `WidgetsBindingObserver`. When the app returns to the foreground while a scan is in-flight (`_pendingScanLearnerId != null`) and no result arrives within 1 second, the scan is marked as cancelled:

- Spinner removed
- Message: *"Scan cancelled — the Gendac app closed before sending a result."*
- **Retry** button appears on the learner row

### 13.2 Biometric Mismatch

When `ClockInResult.success = false`:

- A modal dialog is shown with the learner's name and the `reason` from Gendac
- The failure reason is also shown inline under the learner's name in the list
- A **Retry** button replaces the Clock In button

### 13.3 Gendac Not Installed

Checked before every `sendSync` and `sendClockIn` call via `PackageManager.getPackageInfo`. Shows an error snackbar if not installed.

### 13.4 Network Unavailable

Sync operations check `_isConnected` before attempting server calls. If offline:
- Clock-in is saved locally with `synced = 0`
- Sync operations show *"Cannot sync — no internet connection"*
- Records are picked up on the next **Sync Clocking** or when connectivity returns

### 13.5 Timeout

`GendacBridge.clockInTimeout` is set to **5 minutes**. If the Gendac app does not return a result within that window, a `TimeoutException` is thrown and treated as a cancellation.

---

## 14. Build and Configuration

### 14.1 Build Flavors

| Flavor | Package ID | Purpose |
|---|---|---|
| `local` | `com.example.rlmss.local` | Local development (points to `192.168.0.62`) |
| `staging` | `com.example.rlmss.staging` | Staging environment |
| `production` | `com.example.rlmss` | Production — **this is the flavor the Gendac app targets** |

> **Important:** The Gendac app hardcodes `com.example.rlmss` as the target package. Only the **production** flavor is compatible with the Gendac integration.

### 14.2 Build Tool Versions

| Tool | Version | Notes |
|---|---|---|
| Flutter | 3.47.2 | Minimum required by build system |
| Gradle | 8.14 | Minimum required by Flutter 3.47 |
| Android Gradle Plugin | 8.11.1 | |
| Kotlin | 2.2.20 | |
| Java | 17 | Required by AGP 8.11 |
| Min SDK | 24 (Android 7.0) | Required by `geolocator_android` 4.6.2 |

### 14.3 Server Configuration

**Local development:**
```dart
static const String serverHost = '192.168.0.62';
static const int serverPort = 80;
static const String serverProtocol = 'http';
static const String basePath = '/rlmsv1-main/rlmsv1-main/mobile';
```

**Production:**
```dart
static const String serverHost = 'rlms.rlms.co.za';
static const int serverPort = 443;
static const String serverProtocol = 'https';
static const String basePath = '/mobile';
```

### 14.4 Verify Session API Key Setup

**Option A — Environment variable (recommended for production):**
```apache
# Apache VirtualHost
SetEnv GENDAC_API_KEY your-secret-key-here
```

**Option B — Config file (for local/staging):**
```bash
# Copy the example file to a location outside the web root
cp mobile/gendac_api_key.example.php /var/www/gendac_api_key.php
# Edit and replace REPLACE_WITH_YOUR_SECRET_KEY
```

---

## 15. Known Limitations and Pending Items

### 15.1 Pending — Gendac Team

| Item | Detail |
|---|---|
| **Real biometric scan** | `ClockInIntentTest.razor` → `SimulateScan()` currently always returns `success: true`. The Gendac team must replace this with real face/fingerprint capture and comparison against the faceprint fetched from their API |
| **Scan.razor wiring** | The camera UI scaffold exists (`Scan.razor`) but the action buttons (`FaceClicked`, `LeftHandClicked`, `RightHandClicked`) are empty stubs |
| **Camera crash on Android 16** | The Gendac app logs `GPUAUX: Null anb` on Samsung Android 16 devices. This is a camera surface initialisation issue in their MAUI/Neurotec stack and must be resolved by Gendac |
| **Production API key** | MTL and Gendac must agree on a shared `X-Api-Key` value for each environment (local, staging, production) |

### 15.2 Pending — MTL Team

| Item | Detail |
|---|---|
| **Facilitator ID numbers** | All 188 facilitators in the system have no `f_IDNumber` recorded. The Verify Session endpoint returns `idNumber: ""` for all facilitators until this data is captured. The Gendac app cannot biometrically verify a facilitator without an ID number |
| **Learner ID numbers** | Several learners have `idNumber = 'UNKNOWN'` stored locally because the server was not returning the field before the fix. A full re-sync via **Sync Learners** will update them |

### 15.3 Known Behaviour

| Behaviour | Explanation |
|---|---|
| Gendac session cache | The Gendac API caches valid sessions for up to 5 minutes. A logout in MTL RLMS may not immediately invalidate the Gendac session |
| `singleTask` back stack | Changing `launchMode` to `singleTask` means pressing Back in the MTL app will not return to the previous screen if it was launched from a different task. This is the expected behaviour for `singleTask` and does not affect normal in-app navigation |

---

## 16. Glossary

| Term | Definition |
|---|---|
| **Intent** | Android's standard mechanism for passing data and triggering actions between app components, including across different apps |
| **Activity intent** | An intent that starts an Activity — brings the target app's UI to the foreground |
| **Broadcast intent** | An intent delivered to a BroadcastReceiver — the target app does not come to the foreground |
| **singleTask** | An Android `launchMode` that guarantees only one instance of the Activity exists in the system, always in its own task |
| **taskAffinity** | An Android attribute that defines which task an Activity belongs to; prevents Android from launching it inside another app's task |
| **MethodChannel** | Flutter's mechanism for calling native (Kotlin/Swift) code from Dart |
| **Session ID** | The raw `auth_token` string issued by MTL RLMS login; used as the `sessionId` in all Gendac requests |
| **Faceprint / biometric template** | The mathematical representation of a person's biometric (face or fingerprint) stored by the Gendac system |
| **SAST** | South African Standard Time — UTC+2; all timestamps in this system use SAST |
| **LFS** | Git Large File Storage — used by the rlmsv1 repository for binary files |

---

*End of specification document.*
