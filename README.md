# Flit

A minimal macOS app switcher for people who hate how ⌘Tab reorders apps.

Flit keeps your apps in a **stable alphabetical order** — no more hunting for the window that just jumped to the front. Navigate with vim keys, search across all windows, and see memory usage at a glance. Tokyo Night aesthetic.

![macOS](https://img.shields.io/badge/macOS-13%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5.9-orange) ![License](https://img.shields.io/badge/license-MIT-green)

---

## Features

- **Stable ordering** — apps stay alphabetical, immune to macOS MRU reshuffling
- **Vim navigation** — `h/k` back, `j/l` forward, works across all modes
- **Window picker** — `Space` drills into an app's windows, pick with arrow keys
- **Global window search** — `⌘/` searches all open windows across every app
- **Last-app toggle** — `⌥Tab` instantly flips to your previous app, no UI
- **Memory usage** — RSS shown per app, cross-check with Activity Monitor
- **Ghost detection** — apps with no windows show `—` so you know to open one
- **Hide app** — `⌘⇧H` hides the selected app
- **First-letter jump** — press any letter to jump to the first matching app
- **Number jump** — `⌘1`–`⌘9` to jump directly to a visible slot
- **Live config** — edit `~/.config/flit/flit.json` and changes apply instantly
- **Blur background** — frosted glass panel, configurable opacity
- **Tokyo Night** color palette, SF Mono, no Dock icon

---

## Install

### Pre-built

Download the latest `Flit.app` from [Releases](../../releases) and move it to `/Applications`.

### Build from source

```bash
git clone https://github.com/yourusername/flit
cd flit
bash build.sh
cp -r build/Flit.app /Applications/
open /Applications/Flit.app
```

Requires Xcode Command Line Tools (`xcode-select --install`).

### Grant Accessibility access

Flit intercepts ⌘Tab at the system level and needs one permission:

**System Settings → Privacy & Security → Accessibility → enable Flit**

Then relaunch. You only do this once.

### Launch at login

**System Settings → General → Login Items → add Flit.app**

---

## Keys

### App switcher (`⌘Tab` to open)

| Key | Action |
|-----|--------|
| `⌘Tab` | Open / move forward |
| `⌘⇧Tab` | Move backward |
| `j` / `l` | Move forward |
| `h` / `k` | Move backward |
| `Space` | Enter window picker |
| `⌘/` | Global window search |
| `⌘⇧H` | Hide selected app |
| `⌘1`–`⌘9` | Jump to slot |
| any letter | Jump to first app starting with that letter |
| release `⌘` | Confirm and switch |
| `Esc` | Cancel |

### Window picker (`Space` from app switcher)

| Key | Action |
|-----|--------|
| `j` / `l` or `⌘Tab` | Next window |
| `h` / `k` or `⌘⇧Tab` | Previous window |
| release `⌘` | Raise selected window |
| `Esc` | Back to app list |

### Global search (`⌘/` from app switcher)

| Key | Action |
|-----|--------|
| type | Filter windows by title or app name |
| `j` / `l` or `⌘Tab` | Next result |
| `h` / `k` or `⌘⇧Tab` | Previous result |
| `⌘Return` | Open selected window |
| `Backspace` | Delete last character |
| `Esc` | Back to app list |

### Always available

| Key | Action |
|-----|--------|
| `⌥Tab` | Instantly switch to previous app (no UI) |

---

## Config

Flit writes defaults to `~/.config/flit/flit.json` on first launch.

```json
{
  "accentColor":       "#7aa2f7",
  "backgroundColor":   "#1a1b26",
  "backgroundOpacity": 0.85,
  "fontSize":          13,
  "showIcons":         true,
  "showWindowDots":    true,
  "showNumberHints":   true,
  "showMemory":        true,
  "blurBackground":    true
}
```

| Key | Type | Description |
|-----|------|-------------|
| `accentColor` | hex string | Selection cursor, stripe, and badge color |
| `backgroundColor` | hex string | Panel background (Tokyo Night default: `#1a1b26`) |
| `backgroundOpacity` | 0.0–1.0 | Lower = more blur visible, higher = more solid |
| `fontSize` | int | SF Mono font size for app names |
| `showIcons` | bool | Show app icons in the list |
| `showWindowDots` | bool | Show `●` window count indicators |
| `showNumberHints` | bool | Show slot numbers for `⌘1`–`⌘9` jumping |
| `showMemory` | bool | Show RSS memory usage next to dots |
| `blurBackground` | bool | Frosted glass blur behind the panel |

Save the file — changes apply immediately, no restart needed.

---

## How the right column works

```
Chrome      ●●●●  · 412M
Terminal    ●●    · 89M
Finder      ●     · 45M
Notion            · 210M   [H]
Slack       —
```

- `●` — one dot per visible window, up to 4
- `—` — app is running but has no open windows (ghost). Press `Space` → opens a new window.
- `· 89M` — resident memory (RSS). Roughly matches Activity Monitor.
- `[H]` — app is hidden (`⌘H` was pressed). Flit's `⌘⇧H` does the same.

---

## Why not just use ⌘Tab?

macOS reorders apps by most-recently-used. After an hour of work your switcher looks nothing like it did at the start, and muscle memory for positions breaks constantly. Flit's list never moves.

---

## License

MIT
