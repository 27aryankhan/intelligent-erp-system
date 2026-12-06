<div align="center">

<img src="assets/images/hitam_logo.png" alt="HITAM Intelligent ERP Logo" width="96" />

# Intelligent ERP — HITAM

**Cross-platform ERP client and API gateway for Hyderabad Institute of Technology and Management (HITAM)**

[![CI/CD Pipeline](https://github.com/27aryankhan/intelligent-erp-system/actions/workflows/ci-cd.yml/badge.svg)](https://github.com/27aryankhan/intelligent-erp-system/actions/workflows/ci-cd.yml)
[![Latest Release](https://img.shields.io/github/v/release/27aryankhan/intelligent-erp-system?label=Release&color=10B981)](https://github.com/27aryankhan/intelligent-erp-system/releases/latest)
[![Flutter](https://img.shields.io/badge/Flutter-3.47.6-02569B?logo=flutter)](https://flutter.dev)
[![Android APK](https://img.shields.io/badge/Android-API%2024%2B%20(arm%20%7C%20arm64)-3DDC84?logo=android)](https://github.com/27aryankhan/intelligent-erp-system/releases/latest/download/Intelligent.ERP.apk)

</div>

---

## Overview

**Intelligent ERP** is a Flutter application backed by a Node.js/Express gateway that connects directly to HITAM's WebPros ERP and `hitamexams.org` portals. It delivers real-time academic tracking, background attendance notifications, exam portal access, AI academic assistance, and automatic over-the-air (OTA) APK updates in a dark OLED glassmorphism interface.

---

## Key Features

### Student Portal & Dashboard
- **Real-Time WebPros Sync**: Direct authenticated portal scraping with silent session re-authentication and stream-based UI updates across screens.
- **Attendance & Margin Calculator**: Live attendance ring, subject-wise safe-bunk and recovery class calculations (`75%` threshold), and an interactive simulation calculator.
- **Attendance Activity Heatmap**: GitHub-style 6-day (`Mon–Sat`) contribution grid backed by the daily Academic Register.
- **Academic Modules**:
  - **Marks**: CIE internals and semester SGPA/CGPA breakdown.
  - **Time Table**: Day-wise period schedule with faculty mapping.
  - **Fee Details**: Academic ledger, dues, and payment receipts per academic year.
  - **Backlogs**: Arrears and pending subjects view by semester.
  - **Register**: Daily period-by-period attendance logs.
  - **SPF Performance**: Student Performance Framework cycle and tier tracking.
  - **Profile**: Personal bio-data, academic info, and genuine student avatar loading.
- **HITAM Exam Portal**: Integrated `hitamexams.org` workflows for exam fees, hall tickets, results, and circulars with an animated `ChalkflowGeometry` canvas backdrop.

### Background Sync, Alerts & OTA Updates
- **Closed-App Background Sync**: Uses Android `workmanager` (`BackgroundService`) to periodically check WebPros attendance, evaluate `< 75%` shortage warnings, and sync timetable alarms.
- **Local Notifications**: Scheduled and immediate alerts (`NotificationService`) for attendance changes, fee reminders, active periods, and evening summaries.
- **Mandatory In-App Updater**: `UpdateService` verifies `version.json` against GitHub Raw / backend `/api/update` and downloads & launches the signed release APK from GitHub Releases.

### Backend API Gateway & AI Advisor
- Express 5 server (`backend/server.js`) with `helmet`, `cors`, `morgan`, and express rate limiting.
- Supabase PostgreSQL integration (`@supabase/supabase-js`) with local in-memory fallback.
- Role-based API routes (`/api/auth`, `/api/student`, `/api/faculty`, `/api/parent`, `/api/admin`), notifications, announcements, AI chat (`/api/ai/chat`), and update endpoints (`/version.json`, `/api/update`).

---

## Project Structure

```text
.
├── lib/
│   ├── config/
│   │   └── api_config.dart              # Cloud (Render) & local IP API configuration
│   ├── screens/
│   │   ├── hitam_exam_screen.dart       # HITAM Exam portal UI & workflows
│   │   └── student_portal_screens.dart  # Backlogs, Fees, Time Table, Marks, Profile, Register, SPF
│   ├── services/
│   │   ├── background_service.dart      # WorkManager periodic background sync
│   │   ├── crypto_service.dart          # WebPros AES password encryption
│   │   ├── database_service.dart        # Local persistence helpers
│   │   ├── hitam_ai_service.dart        # AI academic advisor client
│   │   ├── hitam_auth_service.dart      # WebPros login & session cookie management
│   │   ├── hitam_exam_service.dart      # Exam portal API/scraper service
│   │   ├── hitam_scraper_service.dart   # WebPros HTML parsers & live streams
│   │   ├── notification_service.dart    # Local notifications & exact alarms
│   │   └── update_service.dart          # OTA GitHub/backend update downloader & installer
│   ├── widgets/
│   │   ├── animated_rays.dart           # Update overlay shader/canvas rays
│   │   ├── blinking_squares.dart        # Decorative grid widget
│   │   ├── chalkflow_geometry.dart      # Single-stroke maths & geometry backdrop
│   │   ├── github_attendance_heatmap.dart
│   │   ├── glass_components.dart        # Frosted glass cards, pills & AppBar
│   │   ├── hitam_ai_chat_sheet.dart     # Bottom-sheet AI assistant UI
│   │   ├── matrix_rain.dart             # Matrix animation widget
│   │   └── student_photo_widget.dart    # Authenticated/base64 student avatar loader
│   └── main.dart                        # App entry point, AuthGate & Dashboards
├── backend/
│   ├── src/
│   │   ├── config/                      # Supabase client config
│   │   ├── controllers/                 # Route handlers (auth, student, notifications, update, AI)
│   │   ├── middleware/                  # Rate limiters & request middleware
│   │   ├── routes/                      # Express API routes
│   │   └── services/                    # Backend helper services
│   ├── .env.example                     # Required environment variables template
│   ├── server.js                        # Express 5 API gateway (port 5050)
│   └── version.json                     # Backend-served update metadata
├── android/                             # Android project & release signing config
├── test/                                # Flutter unit & widget tests
├── .github/workflows/ci-cd.yml          # CI checks, APK build & GitHub Release workflow
├── sync_hitam.py                        # Python CLI script for WebPros attendance/marks/fees sync
├── package.json                         # Root helper scripts (test, analyze, macOS, APK)
├── pubspec.yaml                         # Flutter dependencies & app version
└── version.json                         # GitHub-hosted OTA update manifest
```

---

## Getting Started

### Prerequisites
- **Flutter SDK**: `3.47.6` (`stable` channel, Dart `^3.13.0`)
- **Java**: JDK 17 (for Android Gradle builds)
- **Node.js**: v18+ (for the Express backend and root npm scripts)
- **Python 3** *(optional)*: `requests`, `beautifulsoup4`, `cryptography` (for `sync_hitam.py`)

### 1. Run the Flutter App

```bash
# Install Dart/Flutter dependencies
flutter pub get

# Run on a connected device or emulator
flutter run

# macOS quick launch / rebuild helpers
npm run open:macos
npm run reopen:macos
```

### 2. Run the Backend API Gateway *(Optional — app defaults to `https://hitamerp.onrender.com`)*

```bash
cd backend
cp .env.example .env
# Fill in SUPABASE_URL, SUPABASE_ANON_KEY, and SUPABASE_SERVICE_ROLE_KEY in .env

npm install
npm run dev    # Watch mode on port 5050
# or
npm start
```

---

## Testing & Code Quality

```bash
# Flutter static analysis (warnings fail CI)
npm run analyze

# Flutter unit & widget test suite
npm run test:flutter

# Backend JavaScript syntax validation
npm run test:backend
```

---

## Building the Android Release APK

The release APK is built strictly for **physical Android devices** (`armeabi-v7a` for legacy 32-bit phones and `arm64-v8a` for modern 64-bit phones), excluding `x86`/`x86_64` emulator binaries to keep the binary compact (~39–40 MB, `minSdk 24` / Android 7.0+ to `targetSdk 36`):

```bash
flutter build apk --release --target-platform android-arm,android-arm64 --split-debug-info=build/symbols
```

Or using the root npm script (also copies `app-release.apk` to `~/Desktop/Intelligent.ERP.apk`):

```bash
npm run build:apk
```

---

## CI/CD & Automated GitHub Releases

The workflow in [`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml) runs on every push/PR to `main` and on `v*` tags:
1. **`test-and-analyze`**: Runs `node --check backend/server.js`, `flutter pub get`, `flutter analyze --no-fatal-infos`, and `flutter test` on pinned Flutter `3.47.6`.
2. **`build-apk`**: Builds the `android-arm,android-arm64` release APK (`Intelligent.ERP.apk`) and uploads it as a workflow artifact.
3. **`publish-release`**: Automatically publishes `Intelligent.ERP.apk` to the GitHub Release when a `v*` tag is pushed (or via `workflow_dispatch`), serving live OTA updates via [`version.json`](version.json).

---

## Download

Get the latest Android APK directly from the [GitHub Releases](https://github.com/27aryankhan/intelligent-erp-system/releases/latest) page:

- **Direct APK**: [`Intelligent.ERP.apk`](https://github.com/27aryankhan/intelligent-erp-system/releases/latest/download/Intelligent.ERP.apk)
