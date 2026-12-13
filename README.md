<p align="center">
  <img src="docs/app-icon.png" alt="Mellow App Icon" width="128" height="128" />
</p>

<h1 align="center">Mellow</h1>

<p align="center">
  <strong>A native macOS Moodle client built with Swift 6, SwiftUI, and Liquid Glass.</strong>
</p>

<p align="center">
  <a href="dist/Mellow-1.0.pkg">Download Installer (.pkg)</a> ·
  <a href="#features--functions">Features</a> ·
  <a href="#installation-pkg">Installation</a> ·
  <a href="#building-from-source">Build from Source</a>
</p>

---

## Overview

**Mellow** (`sa.Mellow`) is a fast, native macOS desktop client for Moodle built entirely with Apple frameworks (**SwiftUI**, **SwiftData**, **WebKit**, **PDFKit**, **Vision**, and **Security**), with zero third-party dependencies. It brings your university courses, lecture PDFs, embedded videos, deadlines, quizzes, and grades into a unified macOS workspace with offline caching and multi-account support.

---

## Features & Functions

### Authentication & Multi-Account Management
- **Moodle Mobile QR Sign-In** — Drag and drop a QR screenshot from Finder, paste from clipboard (`⌘V`), or import a PNG/JPEG/HEIC image to sign in automatically.
- **Direct Credentials & University SSO** — Sign in with a Moodle site URL and credentials, or authenticate through your university's web/SSO portal (`ASWebAuthenticationSession` and in-app portal web login with automatic token/session extraction).
- **Multiple Accounts & Sites** — Connect multiple Moodle sites or accounts, switch seamlessly from the toolbar or Settings (`⌘,`), and keep credentials isolated per account in the **macOS Keychain**.

### Dashboard, Calendar & Deadlines
- **Personal Dashboard** — Displays upcoming assignment due dates with relative countdowns, submission status indicators, and quick-access course cards.
- **Calendar & Deadlines** — Unified timeline of upcoming Moodle calendar events and assignment deadlines with one-click navigation directly to the corresponding course.

### Course Workspace & Built-in Material Viewers
- **Two-Pane Course Browser** — Browse course sections and modules with a filterable **Liquid Glass** bar (`All`, `Resources`, `Assignments`, `Quizzes & LTI`).
- **Native PDF Viewer (`PDFKit`)** — Open and read downloaded lecture slides and PDFs inline with page indicators, zoom controls, fit-to-width, and export options.
- **Embedded YouTube Player** — Automatically detects YouTube links and embeds inside course sections/pages, loads titles via oEmbed, and supports native macOS fullscreen playback.
- **In-App Web Activity Viewer** — Opens Moodle quizzes, LTI external tools, and authenticated web activities directly inside Mellow using your synced Moodle web session cookies, with a quick **Close** control on every opened item.
- **File Downloads & Local Cache** — Downloads course resources with a live progress overlay and caches files locally per module.

### Grades & Global Search
- **Grades Breakdown** — Interactive per-course filter cards paired with a full grade table showing assessment names, grades, percentages, weights, and instructor feedback.
- **Offline Persistence (`SwiftData`)** — Courses, sections, modules, assignments, calendar events, and grades are cached per account so materials remain browsable offline.
- **Quick Search & Shortcuts** — Instant filtering across courses, materials, grades, and deadlines:
  - `⌘R` — Refresh courses, deadlines, and grades
  - `⌘K` — Quick search
  - `⇧⌘N` — Add Moodle account or site
  - `⌘,` — Open Settings

---

## Installation (`.pkg`)

1. Download the macOS installer package from [`dist/Mellow-1.0.pkg`](dist/Mellow-1.0.pkg) (or from the repository's **Releases** page).
2. Double-click `Mellow-1.0.pkg` and follow the macOS Installer steps to install **Mellow.app** into `/Applications`.
3. Open **Mellow** from **Applications** or **Spotlight**.

> **Note:** If macOS Gatekeeper warns about an unidentified/development-signed package on another Mac, right-click `Mellow-1.0.pkg` → **Open** (or allow it in **System Settings → Privacy & Security**).

---

## Building from Source

### Requirements
- **macOS** (Apple Silicon / `arm64`, `MACOSX_DEPLOYMENT_TARGET = 27.2`)
- **Xcode** with macOS SDK 27.2+

### Run in Xcode
Open `Mellow.xcodeproj` in Xcode and run the `Mellow` scheme (`⌘R`).

### Build the `.pkg` Installer Locally
Run the packaging script from the repository root to compile a Release build and generate `dist/Mellow-1.0.pkg`:

```bash
./scripts/build-pkg.sh
```

### Run Unit Tests
```bash
xcodebuild test -project Mellow.xcodeproj -scheme Mellow -destination 'platform=macOS'
```

---

## Project Structure

```text
Mellow/
├── Mellow/
│   ├── App/                 # App entry point, commands, root split view, settings
│   ├── Core/
│   │   ├── Auth/            # Keychain store, QR scanner/parser, SSO & auth manager
│   │   ├── Networking/      # Moodle REST & web session clients, downloader, link parser
│   │   └── Persistence/     # SwiftData models & SyncEngine
│   ├── Features/
│   │   ├── CourseDetail/    # Course split view, PDFKit preview, YouTube & web viewers
│   │   ├── Dashboard/       # Overview & upcoming deadlines
│   │   ├── Grades/          # Course summary cards & grade table
│   │   └── Onboarding/      # QR, direct login, and portal web login sheet
│   ├── Models/DTOs/         # Codable Moodle API response DTOs
│   └── SharedUI/            # Liquid Glass filters, status pills, download overlay
├── MellowTests/             # QR parser & Moodle decoder unit tests
├── scripts/build-pkg.sh     # Automated Release build & macOS .pkg installer builder
├── docs/app-icon.png        # Rendered application icon
└── dist/Mellow-1.0.pkg      # Ready-to-install macOS .pkg setup
```
