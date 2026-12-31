# Sightglass

See how much Claude, Codex, Grok, Kimi, Antigravity and Nexus usage you have left, plus your OpenRouter balance, from your Mac's menu bar.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/panel-dark.png">
  <img src="docs/panel-light.png" width="320" alt="The Sightglass panel. Claude has 72% left, Codex is running low at 18%, Grok has no subscription, Kimi has 50% left and Antigravity has 100% left.">
</picture>

A sight glass is the small window on the side of a tank that shows how full it is. This one sits in your menu bar.

- **What's left:** the limit that will stop you first gets the big number. Other limits sit below it.
- **When it resets:** a countdown and the exact time, plus any early resets Codex or Kimi says you can use.
- **Warnings:** amber at 25% left, red at 10%.
- **Credits:** when your plan runs out and you have credits, the panel and menu bar switch to your credit balance, then back when the plan resets. A row of coins goes out as you spend them. Services report only what's left, so a full row is the most you've had since you last bought some, starting from when Sightglass first sees your balance. A link opens the service's page for buying more.
- **Signed out or no subscription:** each service says so and gives you a sign-in button.
- **Your services, your order:** choose **Customize Services** in the gear menu to drag them into order or turn some off. The menu bar follows the same order.

## Install

You need macOS 14 or later and Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.

```sh
git clone https://github.com/JLSteenwyk/sightglass.git
cd sightglass
./build.sh install
```

This builds the app, puts it in `/Applications` and opens it. To start it automatically, choose **Open at Login** from the gear menu.

Sightglass reads each service through its own command-line tool, so install the ones you use: [Claude Code](https://code.claude.com/docs/en/setup), [Codex](https://developers.openai.com/codex/cli), [Grok](https://docs.x.ai/build/overview), [Kimi Code](https://github.com/MoonshotAI/kimi-code), [Antigravity](https://antigravity.google/docs/cli) or [Fireworks Nexus](https://docs.fireworks.ai/nexus/cli). OpenRouter needs a key instead; see [Keys](#keys).

## How it works

Every five minutes, Sightglass asks each tool for your current limits:

| Service | Source |
|---|---|
| Claude | `claude auth status` and `claude -p /usage` |
| Codex | `account/read` and `account/rateLimits/read` from `codex app-server` |
| Grok | `_x.ai/billing` from `grok agent stdio` |
| Kimi | the local server started by `kimi web --json`, which runs for about a second per check |
| Antigravity | `agy usage --json` |
| Nexus | `nexus status --json`, plus the percentages it saves in `~/.nexus/statusline-refresh` |
| OpenRouter | `openrouter.ai/api/v1/credits`, with a key you add |

These checks don't send a prompt to a model. Sightglass doesn't read your passwords, sign-in tokens or browser cookies, with one exception that you have to turn on, described below. It has no server or analytics of its own. Signing in runs the tool's own login command in Terminal.

### Keys

Two things aren't available from any of these tools. Both are off until you set them up:

- **OpenRouter balance:** choose **Add Key…** and paste a [management key](https://openrouter.ai/settings/management-keys). Make it read-only, so it can't spend credits or change your account. It's kept in your Keychain and sent only to OpenRouter. To delete it, choose **Advanced > Remove OpenRouter Key** in the gear menu.
- **Nexus reset times:** choose **Advanced > Show Nexus Reset Times** in the gear menu. At each check, Sightglass then gets your Nexus key from `nexus key export` and uses it, with your account's email address, to ask Fireworks. Both are sent only to Fireworks, and the key isn't saved.

## Good to know

- The services report percentages, not token counts, so that's what you see.
- These sources aren't all stable, documented interfaces. An update to one of the tools can break its reading until Sightglass is updated.
- Nexus's tool doesn't report when limits reset. You can [turn that on](#keys).
- After you update Sightglass, macOS may ask whether it can use your OpenRouter key. Choose **Always Allow**.
- Grok's tool can leave out how much you've used, such as when a plan has just started. You'll see "Not reported" until it says, with your plan and reset time.
- Claude and Nexus say when they're using credits but not how many are left, so you'll see "On credits" with no balance. Antigravity's credits aren't covered.
- Paid Kimi and Nexus plans and real OpenRouter balances haven't been tested yet. If you have one and the number looks wrong, please open an issue.

## Development

```sh
./build.sh run     # build and open from build/
./build.sh test    # run the checks
./build.sh live    # run the checks and print what your own tools report
./build.sh icon    # redraw the app icon
```

`Sources/Core.swift` holds the parsers, `CLI.swift` runs the tools, `API.swift` handles keys and what they're for, `Store.swift` keeps the state and `Views.swift` draws the panel and menu bar icon.

To add a service, add a case to `ProviderID`, a parser in `Core.swift`, a fetch in `CLI.swift` and a logo in `Assets/logos`.

## Credits

The service logos come from [Lobe Icons](https://github.com/lobehub/lobe-icons) (MIT). They are trademarks of their owners and are used only to identify each service. Sightglass is an independent project, not affiliated with Anthropic, OpenAI, xAI, Moonshot AI, Google, Fireworks AI or OpenRouter.

## License

[MIT](LICENSE)
