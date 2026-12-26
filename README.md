<div align="center">
  <img src="Resources/AppIcon.png" alt="Jiraffe app icon" width="128" height="128" />
  <h1>Jiraffe</h1>
</div>

Lightweight native macOS SwiftUI client for viewing a Jira Scrum board backlog.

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
```

You can also configure credentials via environment variables or the in-app **Settings** (`⌘,`, stored in macOS Keychain).

## Run

```bash
swift run Jiraffe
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
