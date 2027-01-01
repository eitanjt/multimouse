# Controlling this Mac

When a task means operating something on screen (any Mac app, a browser window, an iPhone through iPhone Mirroring), always use the `multimouse` command, and only that. Load the `multimouse` skill first: it has every command, option and error.

- Do not use other screen-control tools, AppleScript clicks or keystrokes, or your own event scripts for this.
- Always start with a name and a true task, for example `multimouse start claude --app Notes --for 'adding the packing list'`, and run `multimouse end claude` when done. Pick another name if `multimouse sessions` shows it in use.
- If MultiMouse cannot do something, say so and ask me before using another tool.
- This is only about operating things on screen. Use files, the shell, APIs and web search as usual. Let `multimouse start --app <App>` open an app, so that it does not land on my screen.
