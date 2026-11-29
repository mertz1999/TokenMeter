<div align="center">
  <img src="assets/icon.png" width="120" alt="TokenMeter icon" />
  <h1>TokenMeter</h1>
  <p>A tiny macOS <b>menu-bar app</b> that shows how much of your <b>Claude Code</b> and <b>Codex</b> CLI subscription you've used — and how much is left.</p>
</div>

<div align="center">
  <img src="docs/screenshot.png" width="320" alt="TokenMeter dropdown showing Claude and Codex usage" />
</div>

## What it does

The top-bar icon reads `C 71% · X 58%` (percent **remaining** for Claude and Codex).
Click it for the full breakdown: usage bars, when each window resets, and your Codex credit balance.

- 🔄 Auto-refreshes every **5 minutes** (or hit **Refresh Now**, ⌘R)
- 🔐 **No setup** — reuses the logins the CLIs already have; tokens are read fresh each poll and never stored or logged
- 🟢 Color-coded: green `<75%` used · orange `75–90%` · red `≥90%`
- 🚀 Optional **Launch at Login**

## Download

Grab the latest `TokenMeter.app` from the [**Releases**](../../releases) section, then:

1. Unzip and drag **TokenMeter.app** to `/Applications`.
2. First launch: right-click → **Open** (it's ad-hoc signed, so macOS asks once).
3. Look for the gauge icon in your menu bar.

## Build from source

Requires macOS 12+ and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/mertz1999/TokenMeter.git
cd TokenMeter
./build.sh                                  # → build/TokenMeter.app (universal)
cp -R build/TokenMeter.app /Applications/    # install
```

No Xcode project, no dependencies — just one `swiftc` compile.

## How it gets the data

| Provider | Credential source | Endpoint |
|----------|-------------------|----------|
| Claude Code | macOS Keychain `Claude Code-credentials` (via `/usr/bin/security`) | `GET api.anthropic.com/api/oauth/usage` |
| Codex | `~/.codex/auth.json` | `GET chatgpt.com/backend-api/codex/usage` |

If a CLI isn't signed in, that section shows a hint (`run claude` / `codex login`) instead of numbers.

## License

MIT
