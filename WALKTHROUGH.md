# Spotlight walkthrough integration contract

Draft pull request. The multi-step coordinator now starts after authentication and connects to native app controls. Feature-local contextual help remains available. Do not merge or ship until the on-device checklist below is verified; a build or unit test is not an end-to-end walkthrough test. Each ID is stable across releases; completion is scoped to account and role. Only events from actual successful actions qualify. Never perform a moderation, upload, or publish operation on the user’s behalf.

## Viewer (7 actions; skippable)

| Stable ID | Feature | Required completion events |
|---|---|---|
| viewer.home-navigation | Open a navigation section | section-opened |
| viewer.featured | Open a featured title | featured-opened |
| viewer.discover | Search for a movie or genre | search-returned |
| viewer.details | Inspect title details | details-loaded |
| viewer.playback | Play a movie and try the controls | playing, paused, seek-completed |
| viewer.continue-watching | Resume partially watched content | resume-playing |
| viewer.downloads-reminders | Open downloads and set a release reminder | downloads-opened, reminder-saved |

## Required release checks

- Actual control remains clickable through a dimmed screen; all other controls are blocked while the overlay is active.
- Continue only enables after successful action; cancel/failure cannot advance. Resume after app restart; invalidate ephemeral evidence if its sample/workspace is missing.
- Navigate to next actual page and scroll to the target without invoking its action automatically.
- Updates only queue new stable step IDs. Help can explicitly replay them. Never infer completion from an opened help card.
- Analyst uses an isolated bundled sample video, survives model availability and permission errors, and must never lock users before a reliable sample flow exists.
- Studio uses a safe training draft or an authorized deliberate operation. Role-limited moderator accounts must not see administrator-only steps.

Progress is saved on Continue per account and role, using stable step identifiers. A skipped optional walkthrough is remembered; Help explicitly replays it. Interrupted partial evidence is discarded rather than crediting an unfinished operation. No walkthrough invokes a moderation, publication, or submission operation automatically.
