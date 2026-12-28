<div align="center">
  <img src="Resources/AppIcon.png" alt="Jiraffe app icon" width="128" height="128" />
  <h1>Jiraffe</h1>
  <p>Lightweight native macOS SwiftUI client for Jira Scrum boards &amp; tickets.</p>
</div>

<p align="center">
  <img src="docs/screenshots/demo.gif" alt="Jiraffe walkthrough" width="900" />
</p>

## Screenshots

| Tempo Week View | Backlog Board |
| --- | --- |
| ![Tempo week view](docs/screenshots/tempo.png) | ![Backlog board](docs/screenshots/board.png) |

| Ticket Detail | Spotlight Quick Open (`⌘T`) |
| --- | --- |
| ![Ticket detail](docs/screenshots/ticket.png) | ![Spotlight Quick Open](docs/screenshots/quick-open.png) |

## Highlights

- **Tempo Timesheets**: calendar-style week view with drag-to-log time ranges, drag-to-resize worklogs, Jira Activity suggestions, starred favorite issues, and weekly/daily hour tracking.
- **Scrum Backlog**: active/future sprints + backlog with drag-and-drop across sprints, inline editing (title, status with transition prompts, priority, points, assignee), multi-select assignee & status filters (`⌥`-click to exclude), and native zoom (`⌘+` / `⌘-` / `⌘0`).
- **Lateral Ticket Tabs**: draggable sidebar tabs, `⌘T` Spotlight Quick Open (multi-project keys, pasted Jira URLs, live search, recents), `⌘L` Copy Link, and `⌘F` search.
- **Full Ticket View**: native multi-paragraph selection, editable title/description/rich fields, subtasks, linked work items, comments (create & edit), in-app Jira link & comment-anchor navigation, customizable Details inspector, and GitHub Pull Requests.

## Requirements

- macOS 14+
- Xcode (with active developer directory set to Xcode):
  ```bash
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
  ```

## Setup

Copy `.env.example` to `.env` and fill in your Jira credentials:

```bash
cp .env.example .env
```

```env
JIRA_BASE_URL=https://your-domain.atlassian.net
JIRA_EMAIL=you@company.com
JIRA_BOARD_ID=42
ATTLASIAN_API_KEY=your-atlassian-api-key
# Optional: enables Tempo week view & time logging
TEMPO_API_TOKEN=your-tempo-api-token
```

You can also configure credentials via environment variables or the in-app **Settings** (`⌘,`, stored in macOS Keychain).

## Run

```bash
swift run Jiraffe
```

Want to try it without Jira credentials? Launch with built-in mock data:

```bash
swift run Jiraffe --demo
```

Or open `Package.swift` in Xcode and press `⌘R`.

## Build & Install App Bundle

Build `build/Jiraffe.app`:

```bash
./scripts/bundle-app.sh
open build/Jiraffe.app
```

To install into `/Applications`:

```bash
cp -R build/Jiraffe.app /Applications/
```

> If moving `Jiraffe.app` to `/Applications`, place your `.env` at `~/.config/jiraffe/.env` or set your API key in Settings (`⌘,`).

## Tests

```bash
swift test
```
