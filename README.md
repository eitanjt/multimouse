<p align="center"><img src="assets/icon.png" width="150" alt="MultiMouse icon: three colored mouse pointers"></p>
<h1 align="center">MultiMouse</h1>
<p align="center"><b>Give Claude its own mouse on your Mac.</b><br>It clicks, types and scrolls in the background while you keep using yours.</p>

<p align="center"><img src="assets/hero.png" width="820" alt="Two named pointers, claude and helper, working in windows behind yours while your own cursor stays normal"></p>

- **You are never interrupted.** Your cursor, keyboard and front window stay yours.
- **It works on a screen of its own, never on yours.** Agents use a private screen that only exists in software, with your apps and logins. A small picture-in-picture view in the corner follows the pointer so you can watch.
- **You always know who is doing what.** Each pointer shows a name, a color and its task.
- **Several at once.** Different agents can work in different windows at the same time.
- **You can stop it any time** from the menu bar icon.

## Start in one minute

Open [Claude Code](https://claude.com/claude-code) and paste this:

```
Set up https://github.com/eitanjt/multimouse for me. Follow "Setup steps for Claude" in its README.
```

Claude installs everything. You only switch on two permissions when System Settings opens:

| Permission | Why |
|---|---|
| **Accessibility** | to click and type |
| **Screen Recording** | to see the window it works in |

Then just ask for something:

> Find my packing list in Notes and add sunscreen.

> In the Chrome window with the sign-up form, fill it in with test data and tell me what breaks.

> On my iPhone, open the Weather app and tell me if it rains tomorrow.

Requires macOS 14 or later.

<details>
<summary><b>I would rather do it myself</b></summary>

1. Install the app and the `multimouse` command:
   ```
   curl -fsSL https://github.com/eitanjt/multimouse/releases/latest/download/install.sh | sh
   ```
2. Switch on the two permissions:
   ```
   ~/.local/bin/multimouse setup
   ```
3. Teach Claude Code to use it:
   ```
   claude plugin install multimouse --marketplace eitanjt/multimouse
   ```
   If that reports an unknown option, run `claude plugin marketplace add eitanjt/multimouse` and then `claude plugin install multimouse@multimouse`.
4. Restart Claude Code.

To make Claude use MultiMouse every time it controls your Mac, add the text of [always-use-multimouse.md](docs/always-use-multimouse.md) to `~/.claude/CLAUDE.md`.
</details>

## Setup steps for Claude

The user asked you to set up MultiMouse. Do these in order, and tell them in plain words what is happening.

1. Check that this is a Mac with macOS 14 or later: `sw_vers -productVersion`.
2. Install the app and command: `curl -fsSL https://github.com/eitanjt/multimouse/releases/latest/download/install.sh | sh`
3. Tell the user that System Settings is about to open and they need to switch MultiMouse on in two places. Then run `~/.local/bin/multimouse setup` with a 10 minute timeout. It waits for them.
4. Install the plugin, which teaches you every command: `claude plugin install multimouse --marketplace eitanjt/multimouse`. If the option is unknown: `claude plugin marketplace add eitanjt/multimouse`, then `claude plugin install multimouse@multimouse`.
5. Ask the user whether you should always use MultiMouse to control their Mac. Only if they say yes, add the text of [docs/always-use-multimouse.md](docs/always-use-multimouse.md) to the end of `~/.claude/CLAUDE.md` (or `$CLAUDE_CONFIG_DIR/CLAUDE.md` if that is set). Keep what is already there.
6. Run `~/.local/bin/multimouse status` to confirm both permissions are on. Then tell the user to restart Claude Code and suggest a first thing to try.

## Use it without Claude

Any agent or script that can run a command can use it. Install it with steps 1 and 2 above, then:

```
multimouse start bot --app Notes --for 'packing list'
multimouse do bot 'click Search' 'type packing' 'key return' look
multimouse end bot
```

`look` saves a picture of the window and lists its controls. A pixel in that picture is the point to click.

| Command | |
|---|---|
| `start <name> --app <app> --for '<task>'` | a new pointer in one window |
| `look <name>` | picture and controls. `--text` for text only |
| `click`, `double`, `right`, `move`, `drag` | by x y, or by a control's label |
| `scroll <name> down 400 --at <x>,<y>` | also in iPhone Mirroring |
| `type <name> <text>`, `key <name> cmd+s` | typing and shortcuts |
| `do <name> '<step>' '<step>' ...` | many steps in one call |
| `sessions`, `end <name>` | who is active, and stopping |

[Every command, option and error message](plugins/multimouse/skills/multimouse/reference.md)

A click sends out a circle, a double click a bigger one, and a right click square outlines. The menu bar icon lists every session with its last action, and lets you end one or pause them all.

## The private screen

Agents always work here. If a window cannot go to the private screen, MultiMouse refuses and says why, instead of using your screen.

| When an agent starts in | It gets |
|---|---|
| a browser | a new window with your logins; yours stay where they are |
| an app that is not running | the app, opened on the private screen |
| any other app | the app's window, which returns to its place at the end. Not the one you are using right now |

The private screen opens with the first session and stays until you close it or quit MultiMouse. The menu bar icon has:

- **Hide Picture in Picture**: takes the small view in the corner away until you choose **Show Picture in Picture**. Agents work the same either way, and your choice is kept when MultiMouse restarts.
- **Show Private Screen**: a live view of everything on it, only for looking.
- **Close Private Screen**: ends the sessions there and brings the windows to your screen.
- **Work on a Private Screen**: on by default, and there is no command for agents to turn it off. Without it, agents work behind the windows on your own screen, and may use `--screen` to act on whatever is on top, which takes your focus.

## Good to know

- **The private screen is not a sandbox.** What runs there can use your files, logins and clipboard, as on your own screen.
- macOS lets apps open windows only on your screen first. MultiMouse hides that behind a still picture of your screen, which stands still for up to half a second. The app's name may flash in the menu bar, and it waits until you stop typing.
- While your Mac is locked, macOS moves no windows. They go to the private screen once you unlock it.
- Your screen may blink when the private screen opens or closes. If macOS moves your windows then, MultiMouse puts them back.
- If you switch to an app whose only window is on the private screen, you will not see it. Close the private screen to get it back.
- **Security:** any program running under your account can use MultiMouse to click and type. Quit it from the menu bar when you do not need it.
- **Privacy:** MultiMouse runs on your Mac, has no account and collects nothing. Pictures it takes go to the agent that asked for them, so whatever that agent sends to its AI service is up to that agent.
- This is an early version. It has only been tested on macOS 27 with Apple silicon.
- The app is not notarized by Apple. The installer above works, but macOS blocks the zip if you download it in a browser.
- It uses private macOS calls, so a macOS update may break it.
- Without the private screen, a window stays behind yours when it is clicked. A few apps still bring themselves up, up to just behind the window you are using: macOS does it when its Writing Tools button appears beside selected text, and iPhone Mirroring may do it on a tap.
- To keep a window behind, clicks carry an unusual click count. A web page that reads the count (`event.detail`) sees 257 for a plain click.
- If you work in another window of the same app, some of your typing can land in the session's window.
- Some apps, such as Chrome, pause while fully covered. MultiMouse wakes them behind a still picture of your screen, so that part of the screen stands still for a fraction of a second.
- While an agent works where you cannot see it, macOS shows its screen recording indicator, also when the corner view is hidden.
- Not supported: the Dock, the system menu bar, dragging between apps, and `--screen` on a second display.

## Update or remove

Run the `curl` line again to update the app, and `claude plugin update multimouse@multimouse` to update the plugin. To remove everything:

```
claude plugin uninstall multimouse
rm -rf /Applications/MultiMouse.app ~/Applications/MultiMouse.app ~/.local/bin/multimouse ~/Library/Application\ Support/MultiMouse
```

If you added the "always use" text to `CLAUDE.md`, take it out too.

## Build it yourself

With Xcode installed, `./scripts/build.sh` makes `dist/MultiMouse.app` with the command inside. `swift scripts/art.swift` redraws the icon.

## Thanks

- [yabai](https://github.com/koekeishiya/yabai) worked out the private calls for focusing a window without raising it.
- [mirroir-mcp](https://github.com/jfarcand/mirroir-mcp) (Apache-2.0), including pull request 115 by neverth, found out how scrolling in iPhone Mirroring works.
- [Cua Driver](https://github.com/trycua/cua) is a larger MIT-licensed project in the same area.

## License

[MIT](LICENSE)
