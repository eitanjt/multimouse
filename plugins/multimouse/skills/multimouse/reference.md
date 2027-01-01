# MultiMouse reference

`<name>` is your session name, 1 to 32 characters. `multimouse help` prints the short version.

## Setup and sessions

| Command | What it does |
|---|---|
| `status` | shows the two permissions; exits 1 if one is off |
| `setup` | opens the permission panes and waits until both are on |
| `windows [<app>]` | window id, app, size, title. Marks windows on another Space or minimized |
| `start <name> --app <app>` | session in that app's front window, moved to the private screen. In a browser: in a new window there. Opens the app there if it is not running |
| `start <name> --window <id>` | session in exactly that window |
| `start <name> --screen` | session on the whole main display. Acts on whatever is on top and takes the user's focus. Refused unless the user turned off **Work on a Private Screen** |
| `  --new` | open a new window of the app, as cmd+N does, and work in that. In some apps cmd+N makes a new note or message |
| `  --for '<task>'` | text under your name, one line, cut at 48 characters |
| `  --color '#RRGGBB'` | pointer color. Otherwise one is picked and remembered for the name |
| `task <name> '<task>'` | changes that text |
| `sessions` | all sessions, their task, last action and when |
| `end <name>` | removes the pointer. Forgotten sessions end after 30 minutes |

**The private screen** is a display that exists only in software. Windows there are never covered, so nothing on the user's screens moves or flashes. The user can watch it from the menu bar icon, close it, or turn it off. A window that cannot go there is refused, and `start` says why.

- Windows that open from yours, such as a pop-up, go there too. Find them with `windows <app>`.
- While the Mac is locked nothing can move. The session starts anyway, and its window moves once the Mac is unlocked.
- A window that was moved returns to its place on `end`. One that was opened for you stays there, and a later `start` with the same name and app uses it again.
- It is not a sandbox: files, logins and the clipboard are the user's.

Starting a name that is already in use replaces that session. Run `sessions` first if another agent might use it.

## Look

| Command | What it does |
|---|---|
| `look <name>` | saves an image to a temporary file and lists controls as `role "label" x y` |
| `look <name> -o file.png` | saves the image there |
| `look <name> --text` | no image; controls and visible text. Fastest way to read or check something |

It captures only your window, plus its open menus, whatever is on top of it. The image is at most 1500 pixels on its long side, and x y are always in pixels of the last image.

## Act

| Command | Notes |
|---|---|
| `click <name> <x> <y>` or `<label>` | left click |
| `double`, `right` | double click, right click |
| `move` | moves the pointer without clicking |
| `drag <name> <x1> <y1> <x2> <y2>` | `--duration` sets how long it takes, 0.4 s by default |
| `down`, then `move`, then `up` | a drag in your own steps, for example to pause over a target. Always send `up` |
| `scroll <name> up\|down\|left\|right <pixels>` | `--at x,y` picks the place, otherwise where the pointer is |
| `type <name> <text>` | into the focused field. Keeps the text as written, so any language works |
| `key <name> <key>` | one key or shortcut |

Options: `--mods cmd,shift,alt,ctrl,fn`, `--button left|right|middle`, `--count 1-3` (3 selects a paragraph), `--duration <seconds>`.

**Labels** match without regard to case: first the exact text, then the start, then any part. A control scrolled out of view is scrolled into view if the app allows it.

**Keys**: letters, digits, `return tab space delete forwarddelete esc home end pageup pagedown left right up down f1`-`f12`, `- = [ ] \ ; ' , . /` and `` ` ``, `plus minus`. Join modifiers with `+`: `cmd+shift+t`, `alt+left`.

## Several steps in one call

`multimouse do <name> '<step>' '<step>' ...`

Each step is a command without the name. Every step is checked before the first one runs, and it stops at the first failure and says which. `wait <milliseconds>` pauses.

```
multimouse do claude 'click Search' 'type weekly plan' 'key return' 'wait 800' look
multimouse do claude 'click 200 340' 'key cmd+a' 'type New title' 'key tab' 'look --text'
multimouse do claude 'scroll down 500 --at 400,500' 'wait 300' look
```

Labels inside a step need no extra quotes: `'click Save As'`.

`multimouse pipe` takes JSON requests on stdin, one per line, and answers the same way, for programs that send many actions.

## When a page does not scroll

Without options MultiMouse picks the way itself. With `--method` it uses one way and reports whether the content moved. Try them in this order:

| Method | How |
|---|---|
| `park` | places the target's own pointer first. Automatic for iPhone Mirroring |
| `trackpad`, `flick` | copies a real trackpad: steady, or fast with momentum |
| `wheel` | plain scroll |
| `focus`, `trackpad-focus`, `flick-focus` | makes the app think it is active meanwhile |
| `raise` | brings the window up for an instant, for apps that pause while covered |
| `keys` | Page Up and Page Down |
| `swipe` | drags with the button held. The app may take it as a tap or move something |
| `front`, `front-drag` | really brings the window to the front for a moment. Interrupts the user, so last |

First check that `--at` is inside the part that scrolls and that you are not already at the end.

## Messages

| Message | What to do |
|---|---|
| `nothing labelled ...` | look, then use the label shown or x y |
| `matches N controls` | use one of the x y it lists |
| `this browser hides its page controls while fully covered` | work from the image with x y |
| `that point is outside the window` | your x y are from an old image; look again |
| `window ... was closed` | `windows`, then start again on the new window |
| `has a menu open that this session did not open` | someone else is using that app; wait and retry |
| `a button is already down` | send `up` first |
| `the user is typing` | wait and retry |
| `the user is in this very window` | use `--new` if a new window will do, otherwise ask the user to switch away |
| `the window is full screen` or `minimized` | ask the user to change that |
| `agents only work on the private screen` | use `--app` or `--window` |
| `the user ended session` or `paused by the user` | stop and ask the user |
| `needs Accessibility` or `Screen Recording permission` | `multimouse setup` |

## Limits

- It cannot use the Dock, the system menu bar, drag between two apps, or use `--screen` on a second display. Use keyboard shortcuts in place of the menu bar, and `start --app <App>` to launch an app.
- A clicked window stays behind the user's. A few apps may still come up to just behind the window in use, such as iPhone Mirroring.
- While a button is held with `down`, or a menu is open, a fully covered browser is not woken, so its page may look older than it is.
- If the user works in another window of the same app, some of their typing can land in yours.
