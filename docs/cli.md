# Command line

```
speedrun test [options] <flow file or folder>...
```

## Options

Speedrun takes `maestro test`'s options. `-p` and `--device` may also come before `test`.

| Option | |
|---|---|
| `-e`, `--env KEY=VALUE` | Set a variable for the flows (repeatable). |
| `--config <file>` | Workspace config (default: `config.yaml` in the folder). |
| `--include-tags a,b` / `--exclude-tags a,b` | Run only the flows with, or without, these tags. |
| `--format junit\|html\|html-detailed\|noop` | Write a report. |
| `--output <file>` | Report path (default `report.xml` / `report.html`). |
| `--test-suite-name <name>` | Suite name in the report. |
| `--debug-output <dir>` | Where each run's logs, screenshots and recordings go (default `~/.speedrun/tests/<date>/`). |
| `--flatten-debug-output` | Write them straight into that folder, without a dated subfolder. |
| `--test-output-dir <dir>` | The same, taking precedence over `--debug-output` (or `testOutputDir` in the config). |
| `-p`, `--platform android\|ios\|web` | Platform (default: the browser when every flow is a [web flow](web.md), else a connected Android device, else the booted simulator). |
| `--device`, `--udid <id>[,<id>...]` | Device serial (`adb devices`) or simulator UDID (`xcrun simctl list devices booted`); `chromium` (Chrome) or `firefox` for the browser. |
| `--headless` | Web: no browser window. |
| `--screen-size <W>x<H>` | Web: the window's size (default 1024x768 headless). |
| `--shard-split <n>` | Split the flows across n devices. |
| `--shard-all <n>` | Run every flow on each of n devices. |
| `-c`, `--continuous` | Rerun the flow when its files change, or when you press Enter. |

## Speedrun's own options


| Option | |
|---|---|
| `--plain`, `--no-ansi` | Plain line-by-line output instead of the live view (the default when the output is not a terminal). |
| `--timings <file.json>` | Write each command's timing to a JSON file. |
| `--port <n>` | The agent's port (default 7777 on Android, on the device: speedrun forwards a free port of this machine to it, so runs on several devices at once never share one). On iOS, each simulator's agent listens on a port of its own, 7778 for the first, the next free one for each other, and a later run on that simulator reuses its agent there: runs on several simulators at once need no `--port`. |
| `--instrument` | Android: run the agent as an instrumentation (a fallback; ~60 ms slower per action). |
| `--animations off\|fast\|normal\|default` | How the device runs animations during the run. `off`: Android's animation scales at 0, the iOS simulator's Reduce Motion on (React Native's animations end at once) and UIKit's 10x faster, the web page's `prefers-reduced-motion` and its animations 100x faster. `fast`: Android's scales at 0.1, UIKit's 10x faster, the web page's animations 10x faster. `normal`: every platform at 1x. `default` (or no option): `off` on Android, `fast` on iOS, `normal` on the web. Android's scales and iOS's Reduce Motion are put back as they were found when the run ends (Ctrl-C too). After a run that was killed (`kill -9`), Android's scales are put back when the next run on that device ends. |

## Other commands


```
speedrun --stop-agent      # stop the iOS agents kept running between runs
speedrun update [version]  # install the latest release (or the one named) where this one is
speedrun fast-boot [--device <id>] [--headless] [--off]  # boot an emulator or a simulator without what tests do not use
speedrun --version
speedrun --licenses        # its license and those of the code built into it
speedrun --help
```

`speedrun update` downloads the release with the installer (`install.sh`) into the folder the
running `speedrun` is in (installed with Homebrew: `brew upgrade speedrun`), leaving your PATH and shell profile alone, after checking the
download against the SHA-256 published with it. A speedrun built from source refuses: update
it with `git pull` and `./build.sh`.

`speedrun fast-boot` turns off what apps and tests do not use, then boots the device: an
Android emulator's preinstalled apps (`--device` takes an AVD's name, `emulator -list-avds`, or
a running emulator's serial), an iOS simulator's background services (its UDID). A CI
runner's first minutes go to the tests instead. `--headless` boots the emulator without its
window (one running with a window is restarted without it), which spares the computer the
memory and CPU of drawing it; an iOS simulator has no window unless Simulator.app is open.
See [Running on CI](ci.md#android-boot-the-emulator-with-speedrun-fast-boot).

`speedrun test`, `speedrun session start` and `speedrun --version` end with a line when a newer
release is out. They ask GitHub at most once a day, in the background (a command never waits
for the answer), and not on CI (`CI` set) or with `SPEEDRUN_NO_UPDATE_CHECK=1`.

A session keeps a device connected between commands ([Sessions](sessions.md)):

```
speedrun session start --app <appId or URL> [--platform android|ios|web] [--device <id>] [--headless] [-e KEY=VALUE]...
speedrun look [--shot] [--all]  # the screen, a line per element, each with a ref (@7)
speedrun do '<command>'...      # flow commands; @7 stands for that element's selector
speedrun session log            # the commands that passed
speedrun session save <file>    # them as a flow file
speedrun session clear          # start the recording over
speedrun session status
speedrun session stop
speedrun mcp                    # the session's verbs as an MCP server, on stdin and stdout
```

## Environment variables


| Variable | |
|---|---|
| `SPEEDRUN_IDLE_S` | iOS: seconds of inactivity before the agent stops (default 600). |
| `SPEEDRUN_DEBUG=1` | Print every screen read and shell command with its time. |
| `SPEEDRUN_CHROME` | Web: the Chrome or Chromium to run (default: see [Web](web.md#chrome)). |
| `SPEEDRUN_FIREFOX` | Web: the Firefox to run with `--device firefox` (default: see [Web](web.md#firefox)). |
| `SPEEDRUN_NO_UPDATE_CHECK=1` | Do not ask GitHub whether a newer release is out. |
| `SPEEDRUN_NO_BROWSER_UPDATE=1` | Web: do not check once a day for a newer Chrome for Testing or Firefox than the one in Speedrun's cache (see [Web](web.md#chrome)). |
| `SPEEDRUN_SESSION_IDLE_S` | Seconds without a command before a session ends (default 3600). |
| `SPEEDRUN_LONG_PRESS_MS` | How long `longPressOn` holds, for an app whose own long-press delay is longer than usual. |
| `SPEEDRUN_PACED_TYPING=1` | Android 14 and later: `inputText` sends each key once the one before has changed the field, instead of as fast as the app takes them. About one frame more per character. `inputText` already checks the field and puts in what it missed; pacing makes a keyboard app on a slow emulator (a software GPU) lose fewer characters to begin with. |
| `SPEEDRUN_CLEAR_STATE_REINSTALL=1` | iOS: `clearState` reinstalls the app, as Maestro does, instead of emptying its folders (~0.7 s slower). |
| `SPEEDRUN_CONDITION_TIMEOUT_MS` | How long a `when: visible` (or `notVisible`) waits for its element (default 7000, as Maestro); a condition's own `timeout` takes precedence. See [Conditions take up to 7 s](maestro-compatibility.md#conditions-take-up-to-7-s). |
| `MAESTRO_*` | Passed to flows as variables, as in Maestro. |

## Exit status

Speedrun exits with status 1 when a flow fails. A suite prints one line per flow, then
`N/M Flows Passed` or `N/M Flows Failed`.
