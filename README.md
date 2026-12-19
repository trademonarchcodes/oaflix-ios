# OAFLIX iOS

Native iPhone and iPad development repository for Devlyon's OAFLIX platform, using SwiftUI and AVFoundation. The first milestone is Viewer. Studio and Analyst will each receive separate native targets while sharing backend contracts and branding.

## Viewer milestone

- Existing Supabase account sign-in (Keychain-backed session and refresh); no new database or credentials.
- Approved catalog, featured cards, genre navigation, searchable Discover, Shorts, Courses, animation, sermons and My List.
- Signed media and artwork URLs; parent-series and release checks.
- Native AVPlayer, branded and creator opening clips, combined seek timeline, user-scoped local cursor, and feature-relative server history compatible with Android.
- Centered white caption overlay with selectable sidecar SRT/WebVTT tracks and off option.
- Five-second feature-only next episode hint, end-notification-driven auto-next and stored preference.
- Pause and obscure video on detected recording or mirroring. **iOS cannot guarantee blocking every screenshot.** No DRM is included at this milestone.

## Build and simulator

Requires a Mac with Xcode 16+ and XcodeGen. Run `brew install xcodegen` and `bash scripts/generate-project.sh`. Open `OAFLIX.xcodeproj` and run scheme `OAFLIXViewer` in an iPhone simulator. GitHub Actions builds and tests, and packages an unsigned simulator .app as a zip. It is not an Android APK and cannot be installed on Android. A compatible hosted simulator can use the zip for browser testing; hosting needs its own account/setup.

## Parity work remaining

This initial development build is not a production release. Still required: production accessibility and UI review against the Android reference, external audio, automatic video retries, offline downloads, notification service, watch-history reconciliation across devices including intro transitions, trailers, registration/password recovery inside the native app, creator application, app-store release workflows, Studio and Analyst native ports and device verification. The platform's APK updater will not be copied to iOS: Apple distribution uses App Store or TestFlight. No backend schema or data is changed.

Branding: the in-app `Brand` image is Devlyon's supplied red OAFLIX logo. The launcher uses a separate, opaque 1024×1024 raster of the active Android Viewer/Studio adaptive foreground vector and #080808 background, with the original path geometry, fills, strokes and opacity retained (`branding/oaflix-android-launcher.svg` and `.png`). iOS applies its own home-screen icon mask. Do not use the in-app logo to generate launcher icons.
