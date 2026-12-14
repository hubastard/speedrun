# Speedrun: development notes

How speedrun is built and how it behaves in detail, for working on it. Using it:
`README.md` and `docs/` (command line, Maestro compatibility, troubleshooting). Benchmarks and
what is still slow: `dev/TO_IMPROVE.md`.

## Pieces

- `agent/android/` — Kotlin APK that runs on the device. One `UiAutomation` connection gives it the
  accessibility tree of every app, per-window frame stats and accessibility events. It
  listens on `127.0.0.1:7777` (on the device) and speaks a tiny binary protocol (documented
  at the top of `Agent.kt`): read the screen (`TREE`, `FIND`, `SCREEN` for all windows), act
  (`TAP`, `KEY`, `SWIPE`, `TYPE`, `ERASE`, `PRESS`), wait (`SETTLE`, `MARK`), plus `SHELL` and
  `SCREENSHOT`. Settle detection watches window switches, the active
  window's frames and accessibility events, then confirms with a main-thread idle probe
  (and, in a React Native app, an idle JavaScript thread: `JsThread.kt`).
  Reads go through the connection's node cache, which accessibility events keep current:
  a read refreshes the root and the ~50 nodes fetched with it, and serves the others from
  the cache. Compose sends no events to a UiAutomation client (only while an accessibility
  service is enabled), so a Compose node removed stayed matched (issue #2): while the last
  read showed Compose content (a `androidx.compose.ui.platform.` host view, or a node whose
  extra data keys are Compose's, `androidx.compose.ui.semantics.id`), each read empties the
  cache first (`clearCache`, API 34+; setting the service info below). A bottom sheet's, a
  dialog's or a popup's window has no `ComposeView` (its host reads as a ViewGroup): issue
  #9's app, a panel in such a window, read a dot that came on a tab and a row's detail
  from the cache, never (3 ms reads of the same node count for 17 s; the key service of
  v0.4.7 hid it, Compose sending events while a service is on). That
  costs the app building every node again, ~0.5 ms each (a 134-node screen: ~100 ms a
  read against ~10 ms cached; no prefetch strategy did better); View-based apps keep it.
  Only Compose in the active window or an app's window (`TYPE_APPLICATION`: its dialogs,
  sheets, popups) counts: Android 17's status bar is Compose, and from v0.2.3 to v0.4.11 it
  emptied the cache before every read of every app (bench/app's lists read in ~85 ms
  against ~22 ms cached; Drag 17.4–18.1 s, now 16.5–16.7 s).
  Walks leave out a node not visible to the user and what it holds, but for AndroidView's
  holder (`androidx.compose.ui.viewinterop.`): while any accessibility service is enabled,
  Compose reports it not visible, to keep TalkBack's focus off it, and the key service is one.
  The views in it report their own visibility (an off-screen page's are left out there). A
  React Native page in react-native-pager-view 9, a Compose `HorizontalPager` of AndroidViews,
  read as an empty pager (issue #34).
  Two entry points share that logic (`Agent.kt`) and differ in how input is injected
  (`Injectors.kt`):
  - `ShellMain` (default): started with `app_process` as the shell user, which holds
    `INJECT_EVENTS`, so taps go straight to the hidden input manager, async but for a
    touch's DOWN, which waits for the input dispatcher to pick its window (~1 ms per tap).
    It builds its own `UiAutomation` the way `uiautomator dump` does.
  - `AgentInstrumentation` (fallback, `--instrument`): injects through
    `UiAutomation`, which syncs input transactions before DOWN and after UP (~60 ms per tap).
- `agent/ios/` — the iOS agent: an XCUITest runner serving the same protocol, for simulators
  (see `agent/ios/README.md`). `build.sh` packs its test run file and runner app
  (`agent/ios/build/agent.tar.gz`) into the binary, named by a hash of their contents; the
  first iOS run unpacks it into `~/Library/Caches/speedrun/ios-agent-<hash>` (deleting other
  builds' folders but one a runner was started from), so a release is one file.
- `host/web.odin`, `host/web/agent.js` — the web "device": Chrome driven over the DevTools
  protocol through `--remote-debugging-pipe` (Chrome reads requests on its fd 3 and writes
  answers and events on fd 4, each a JSON message ended by a NUL; Chrome is forked with the
  pipe there and Playwright's flags, in its own session). An agent thread in the speedrun
  process serves the same binary protocol as the device agents on 127.0.0.1 (a random port,
  the per-run token first), so the runner, sessions and MCP drive the browser as a device,
  plus web ops (25-33: navigate, clear an origin's data, CSS matches, launch arguments as
  globals, geolocation, screencast, wait for a change, scroll into view, wait for an element
  to stop moving). `agent.js` is added
  to every new document (`Page.addScriptToEvaluateOnNewDocument`) and set up again through
  `WEB_AGENT` when a window keeps its object across documents (`window.open`'s about:blank,
  which Chrome runs no script for). It reads the page with Maestro's rules (maestro-web.js)
  and settles from what the page reports: DOM mutations, input, scrolls, focus, layout
  shifts (Chrome's `layout-shift` entries; an image's load alone is no change), requests in
  flight (fetch and XHR wrapped), short timers an event set (setTimeout wrapped; not those a
  timer or a ResizeObserver callback sets, so polling loops and resize debounces do not
  count, nor one due with an animation that does not count: a transition library's cleanup)
  and running animations that move other elements (a layout property on an in-flow element).
  An animation that moves only its own element (a transform, or anything absolutely
  positioned: a drawer, a menu, a field's label, a button's ripple) is left to the tap: before
  each tap the runner asks `steady` for the target and its containers, and the hit test
  (Chrome's, which honors pointer-events) decides whether something else would take it. On
  the Real World App (Material UI) this took the 7 journeys from 16 s to 4.4 s. A settle ends
  one frame after the last change, and a lookup waits for the next change (`waitChange`)
  rather than polling. Nodes that change continuously (restless, as on iOS) stop counting.
  The agent's own timers use the page's original setTimeout (the wrapped one would count
  them as the page's work). Page targets are auto-attached paused (`Target.setAutoAttach`
  `waitForDebuggerOnStart`) so the script is in before the page runs; a pop-up becomes the
  driven page. Dialogs are accepted. Chrome: `SPEEDRUN_CHROME`, the headless shell or the
  installed Chrome, else Chrome for Testing downloaded into the cache. A cached browser (Chrome
  for Testing's, Firefox's) is refreshed once a day before it starts (`web_refresh`,
  `firefox_refresh`: the stamp `<cache>/<kind>.checked`, written whatever the answer, so an
  offline machine asks again tomorrow): a newer stable is downloaded and used, and
  `browser_prune` keeps the newest two copies (a shard that started on the previous one keeps
  its files). Chrome's output goes to
  `speedrun-chrome.log` in its profile, quoted when it does not start; when that log blames
  the sandbox (Ubuntu 23.10+ restricts unprivileged user namespaces, so Chrome exits at
  once on GitHub's ubuntu-24.04 runners), `web_start` starts it again with `--no-sandbox`
  and prints a note; CI allows the namespaces instead (sysctl
  `kernel.apparmor_restrict_unprivileged_userns=0`). A killed run leaves
  its profile folder (`speedrun-chrome-<pid>-*` in the temp folder); the next run deletes
  those whose pid is gone. `SPEEDRUN_WEB_DEBUG=1` prints every DevTools message and, per
  settle, the work it last waited for.
- `host/web_firefox.odin` — Firefox (`--device firefox`) over WebDriver BiDi, the same web
  ops and the same `agent.js`, `Web.firefox` choosing the branch in `web.odin` where the
  protocols differ. Firefox has no pipe: it opens a WebSocket port (`-remote-debugging-port
  0`, the port read from its log, "WebDriver BiDi listening on ws://127.0.0.1:N"), and a
  minimal client (`ws_connect`, `ws_send`, `ws_decode`, masked frames out, pings answered)
  decodes frames into the same NUL-separated inbox `web_next` reads. BiDi answers carry
  `"type": "error"` with a name and a message; events have no session, the context is in
  their params. `agent.js` goes in as a preload script (`script.addPreloadScript`, before
  the page's scripts in every document); `script.evaluate` returns typed remote values
  (`bidi_value` makes them plain JSON). Clicks, keys (WebDriver's codes for Enter and the
  like) and the wheel are one `input.performActions` each. Navigation state follows
  `navigationStarted`, `domContentLoaded`, `fragmentNavigated` and `navigationFailed`; the
  back-forward cache is off in the profile (a page it restores sends no domContentLoaded:
  each command after a Back waited 10 s). Firefox's first tab is a blank page of the
  browser's own that page scripts cannot run in, and a headless window's page has no focus
  (`:focus` never matches, a `<select>` shows no options): each run opens a tab of its own,
  closes the first and activates it. Firefox starts with `MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1`
  for what BiDi lacks, run in the browser window's own context (`moz:scope: chrome`):
  `setDarkMode` sets `layout.css.prefers-color-scheme.content-override` (0 dark, 1 light,
  light in the profile from the start, as Chrome's headless default), and `clearState`
  calls `Services.clearData.deleteDataFromPrincipal` for the origin (a new user context per
  flow took 170 ms more). Firefox allows one session ("Maximum number of active sessions"
  for a second client). It has no layout-shift entries, so there an image's load counts as
  a change, and no page-wide animation rate, so `--animations fast`/`off` set
  `__speedrunAnimationRate` for `agent.js` to speed each animation as it starts. A run costs
  about 1.2 s more than Chrome's: the port opens after ~0.5 s and `session.new` takes ~0.7 s
  (no preference shortened either). Inside Claude Code's sandbox only the Firefox in
  /Applications starts (others print "Could not find profile folder": the sandbox denies
  `~/Library/Application Support/Firefox`); Playwright's Firefox fails there the same way.
- `host/` — the `speedrun` binary (Odin). One persistent TCP connection through
  `adb forward`, `TCP_NODELAY`, a reused receive buffer and arena-allocated strings.
  - `main.odin`: command line and the latency benchmark. Its steps locate their target with
    `FIND` (the app searches its own hierarchy, one round trip) and read the full `TREE` only
    when that finds no visible exact match.
  - `device.odin`: the agent's lifecycle. The agent APK is embedded in the binary; each run
    pushes it if the device does not have this build yet, starts it, forwards a free port of
    this machine (adb picks it: `adb forward tcp:0`) to the agent's and stops it at exit
    (Ctrl-C too): runs on several devices at once each have their own forward (one port for
    all moved it from run to run, and the first to exit removed the others', issue #3). On iOS the runner stays up for the next run; Ctrl-C ends
    only one that never answered, without asking it: it serves one client at a time, and
    the run's own connection is still open (a ping there waited forever, and Ctrl-C did
    nothing). A second Ctrl-C exits at once, whatever the cleanup is doing.
  - `yaml.odin`, `flow.odin`, `runner.odin`, `console.odin`: reads flow files, runs them and
    prints their progress (see below).
  - `js.odin`, `js/`: JavaScript for flows, on QuickJS-ng (vendored in `js/quickjs-ng`, MIT):
    `engine.c` wraps it, `prelude.js` sets up what flow scripts see, including `faker`
    with Datafaker's English word lists (`js/datafaker`, Apache-2.0) and `Intl.DateTimeFormat`
    with ICU 76's date data (`js/intl`, Unicode-3.0; see below).
  - `system.odin`: commands that change the device rather than tap the app (permissions,
    launch arguments, orientation, dark and airplane mode, location, media, recording).
  - `image.odin`, `image/`: screenshot cropping and comparison, with stb_image (vendored,
    public domain).
  - `clearstate.odin`: iOS `clearState`. It empties the app's containers from the Mac (its
    data container, app groups' but those another app shares, which a reinstall keeps, and
    extensions'; `simctl listapps` lists them), deletes its TCC
    rows, resets its location authorization if locationd has one, and deletes app-group
    preferences through cfprefsd (`simctl spawn … defaults delete <path>`: cfprefsd serves
    them from its cache once their file is gone; the app's own are dropped with its process).
    ~0.3 s where reinstalling took ~1 s, and the next launch is ~0.1 s faster. SpringBoard
    holds the notification setting in memory (`Library/BulletinBoard/VersionedSectionInfo.plist`
    is only its copy), so when it differs from what the launch asks for, or usernotificationsd
    has notifications scheduled or delivered for the app, the app is reinstalled (the debug log
    says why; `SPEEDRUN_CLEAR_STATE_REINSTALL=1` always does).
    It reads binary plists itself (NSKeyedArchiver archives included).
  - `fast_boot.odin`, `fast_boot/`: `speedrun fast-boot` (`slim` until v0.2.10, still
    accepted but no longer documented), an iOS simulator's background services turned off
    (SimSlim's list, MIT, less what apps call). It writes launchd_sim's store of turned-off
    services (`/private/var/tmp/com.apple.CoreSimulator.SimDevice.<udid>/disabled.plist`)
    while the simulator is off, so they never start; the boot then reads back
    `launchctl print-disabled` to check. Where the services cannot be turned off (before iOS
    18.5, the store unwritable) or the check finds them on, it warns and the simulator is
    still booted, exit 0: a CI script needs no fallback to simctl. Only first boots gain: a
    settled simulator idles at ~1% of a core either way.
  - `fast_boot_android.odin`, `fast_boot/android-apps.txt`: the same command for an Android
    emulator (`--device`: an AVD, booted or not, or a running emulator's serial; phones and
    tablets are refused). `pm disable-user --user 0` turns the listed preinstalled apps off;
    it is stored in the AVD's data, so it holds through reboots and needs none. On an AVD it
    boots (`emulator -avd <name> -no-boot-anim`, `-no-window` with `--headless`, in its own
    session through perl's setsid, its output in `$TMPDIR/speedrun-emulator-<avd>.log`), the
    apps go off once it has booted (off during the boot instead, they cost the same after it).
    `--headless` restarts an emulator running with a window (`adb emu kill`), with the flags
    its qemu process shows in `ps`, less Android Studio's. Only first boots gain, as on iOS:
    a new API 36.1 Google APIs AVD (4 cores, 2.5 GB, M1 Pro) spent 204-212 CPU seconds in the
    minute after its boot and 45-57 in the next; with the apps off, 104-117 and 5-14 (off
    during the boot, or right after a plain one, as on CI after the emulator action). An emulator
    that booted before ran bench/app's suite in 407 s with them on or off (no stalls, the
    same 5.1 GB peak). Kept on: what an app's intents or SDKs reach (the list's header).
- `build.sh` — builds the agent APK, the JavaScript engine and the image codecs, then
  `./speedrun` around them.
  Run it once (and after changing `agent/android/` or `host/`); nothing rebuilds at run time.
- `bench/app` — Speedrun Bench, a React Native app made to be tested (with a screen in Jetpack
  Compose and SwiftUI), and its 21 flows: the
  regression suite (every command and selector, on Android and iOS with the same files) and
  the benchmark against Maestro (`bench/app/bench.sh`; see its README).
- `bench/flutter` — Flutter Bench, a Flutter app with the Flutter patterns test tools trip
  on (merged row labels, a modal bottom sheet's list, a TabBarView, keyboards without a
  Done key), and its 8 flows, on Android and iOS (`bench/flutter/bench.sh build|test`).
- `bench/compose` — Compose Bench, a Jetpack Compose app (no other toolkit around it) with
  the Compose patterns test tools trip on (a modal bottom sheet's list and an Activity started
  from it, Material 3 tabs over a pager, text fields), and its 4 flows, on Android
  (`bench/compose/bench.sh build|test`).
- `bench/settings` — the Settings benchmark, `bench_scenario_android.yaml` and
  `bench_scenario_ios.yaml`: 14 commands per lap on Android's and iOS's Settings app
  (navigation two levels deep, scrolling both ways, text input), `-e TIMES=3` for three laps;
  `dev/compare.sh bench/settings/bench_scenario_android.yaml -e TIMES=3`.
- `dev/flows/features.yaml` — coverage of the supported commands on Android's Settings, each tap
  checked by an assertion; `dev/flows/javascript` (no app needed) and
  `dev/flows/device/settings.yaml` (Android) cover scripts and the device commands;
  `dev/flows/notifications` the iOS notification alert (its test app:
  `dev/flows/notifications/install.sh`).
- `dev/flows/web` — the web regression flows, on a small site in `dev/flows/web/site`
  (serve it on 127.0.0.1:8781, see its README): navigation, clearState and launch arguments,
  forms and a `<select>`, scrolling (a list in a box, rows made as it scrolls, the page),
  late content, a sliding panel, a ticker, double and long presses, dialogs, an iframe, a
  pop-up window, dark mode, geolocation.
- `dev/compare.sh` — one flow with speedrun, then Maestro, side by side per command (see
  `dev/TO_IMPROVE.md`).

## Who can connect to what

- The agents listen on 127.0.0.1, the device's on Android and the Mac's on iOS, where others
  connect too: any app on the Android device (and the agent runs `SHELL` as the shell user),
  any program or user of the Mac. A connection starts with the agent's token, 32 hex
  characters the host makes at each start (`new_agent_token`): on the agent's command line on
  Android (an app cannot read another user id's), in the runner's environment on iOS and in
  `~/.speedrun/agents/ios-<port>.token` (0600), which a later run reads to use the runner
  still up. The agent closes a connection that does not start with it within 5 s.
- Each simulator's runner has a port of its own (simulators share the Mac's loopback, issue
  #23): `~/.speedrun/agents/ios-<port>.udid` names the simulator it was started for. A run
  takes its simulator's record, else claims the first port from 7778 with none, nothing
  listening and no runner starting (`ios_port_for`: the record is created exclusively, so runs
  starting at once on two simulators get two ports); another simulator's record is taken over
  once nothing listens on its port and it is older than a runner's start. `--port` wins and
  moves the simulator's record there. Before, every run looked for its runner on 7778 and quit
  one serving another simulator, mid-run included.
- The session server (127.0.0.1, a random port): each request carries the token from
  `session.json`. The session folder is 0700 and its files 0600; `session serve` gets the
  token in its environment, not its command line (`ps` shows those to every user). It serves
  one client at a time: one silent for 5 s, or announcing over 16 MB, is dropped.
- The key service's provider (`com.speedrun.agent.keys`, exported, KeyService.kt) sends key
  presses into the focused field and says whether input has started on it: it serves the
  shell user and root only (`Binder.getCallingUid()`), and the service is on only during a
  run. The service reads window content only to find the focused field as input starts, and
  hands nothing it reads to anyone.
- The Android agent's `SHELL` is no shell: it splits the command on spaces and runs it, so a
  flow's values (an app id) cannot add commands. Only `adb shell` strings go through a shell
  (launch arguments: quoted, `sh_quote`). `openLink`'s link is the exception, by design: one
  with a space, `"`, `$`, a backquote or `\` goes to `am start` through adb's shell inside
  double quotes, unescaped, so a flow can append `am start`'s arguments after it (issue #29).
  A link made from outside data (an `http` response) can then run commands on the device as
  the shell user: a flow should check such a link first.
- Flow scripts' `http` runs curl for http and https only, redirects included: no `file://`.
- Temp files come from `private_temp_file` (created exclusively, 0600): a shared Linux /tmp
  can hold another user's link under a predictable name.
- Releases: `install.sh` (and so `speedrun update`) checks the package against the SHA-256
  published next to it. The new-release check (`update.odin`) is one request a day to
  GitHub's API, in the background.

## Setup

1. Android: the SDK with `adb` on PATH, an emulator running (or a device with USB debugging).
   iOS: Xcode (27 tested) and a booted simulator.
2. To build: JDK 17 (Gradle comes from the wrapper in `agent/android/`, 9.8.2, downloaded on first
   run), Odin and a C compiler (`cc`) on PATH; Xcode for the iOS agent (skipped without it).
   Then, once:

```
./build.sh
```

`./speedrun` then needs only `adb` (Android) or Xcode's command-line tools (iOS), and `curl`
for flows whose scripts make HTTP requests.

The benchmarks and test apps (Speedrun Bench and its flows, the journey, the web and agent
benchmarks) are `bench/`, a git submodule: the repository
[hubastard/speedrun-bench](https://github.com/hubastard/speedrun-bench), kept apart so their
dependencies (Expo, Appium, Playwright, Cypress) stay out of this repository's dependency
graph and security alerts. `git clone --recursive`, or `git submodule update --init` in a
clone; building speedrun needs none of it. A change there (a new screen and its flow for a
fix) is a commit in `bench/`, pushed to that repository, then a commit here that moves the
submodule to it (`git add bench`): each speedrun commit names the benchmarks it was tested
with.

## CI (GitHub Actions)

- `.github/workflows/release-linux.yml`: on a `v*` tag, builds speedrun on Ubuntu (Android
  only: the iOS agent needs a Mac) with `package.sh` and attaches
  `speedrun-<tag>-linux-x86_64.tar.gz` to the tag's release, creating the release if it has
  none yet, with its SHA-256 (`<package>.tar.gz.sha256`, which `install.sh` checks). The
  macOS package is still built and attached by hand: `./package.sh`, then
  `gh release upload <tag> dist/<package>.tar.gz dist/<package>.tar.gz.sha256` (both in one
  upload: an install in between would find no checksum and refuse), then
  `gh workflow run update.yml -R hubastard/homebrew-tap`: the tap's formula follows the latest
  release once both packages and their checksums are on it (the workflow also runs every 6
  hours). The workflow creates the release with a placeholder for its notes: write them
  (`gh release edit <tag> --notes-file <file>`, what changed for users, as the earlier
  releases). Run it by hand (`gh workflow run release-linux.yml -f tag=v0.1.7`) to rebuild a tag.
  Before tagging, the READMEs take the benchmarks' latest numbers: `bench/results.py readme`
  writes the tables between `<!-- results:NAME -->` markers again in this README and the
  benchmarks' own, from `bench/results/history.jsonl` (every full benchmark run on a Mac adds
  to it, and `bench/results/` has the pages). Commit them in `bench/`, then here with the
  release's commit. Nothing else writes the READMEs' numbers.
- `.github/workflows/journey.yml`: after every push to `main`, builds speedrun, downloads
  the prebuilt Speedrun Bench for these sources (builds it, with Node, when the release has
  none: setup-node alone took 3-4 minutes on the macOS runner) and runs the benchmark
  journey (`bench/journey/journey.yaml`) with speedrun on an Android 15 emulator (Ubuntu,
  KVM) and an iOS simulator (macOS runner, the newest Xcode installed). The JUnit report
  and the debug output are kept as artifacts. After a push (not a run started by hand), the
  `record` job adds the journey's and the web flows' times to the `bench-history` branch
  (`bench/results.py ci`, from each job's `bench-env.json` and reports): its README has a row
  per push, flagged where a benchmark got 15% slower than the median of the 5 pushes before,
  and a page per benchmark has each step's or flow's time. The branch holds only those files;
  the job pushes to it with the workflow's token, one record at a time.
  The iOS job boots its simulator with `speedrun fast-boot`, in the background while the iOS
  agent builds, from a speedrun built in seconds without it (`SPEEDRUN_NO_IOS=1`). After the
  journey, the sign-in flow clears the app's state as the journey left it, and the step fails
  when clearState reinstalled the app instead of emptying its folders (the flow passes
  either way).
  The Android job turns error dialogs off (`hide_error_dialogs`) and ends the home app,
  which closes a "Pixel Launcher isn't responding" dialog already up: a freshly booted
  emulator's launcher often stalls, and once its dialog came up as the journey typed the
  phone number, which never reached the field. speedrun answers those that still show
  (under "Maestro flow files"). The iOS agent started in 37-78 s on CI's just-booted
  simulator, and took over 90 s in 4 of 5 runs on 2026-10-28: `IOS_START_TIMEOUT` is 4
  minutes. The iOS job builds speedrun
  without the Android agent (`SPEEDRUN_NO_ANDROID=1`: the binary embeds an empty agent,
  `-define:ANDROID_AGENT=false`, and refuses Android devices), so it needs no JDK: setting up
  Java and the Gradle build took 5 of its minutes. The Android emulator has a Pixel 7's
  screen (`profile: pixel_7`): the default, 320x640, put the journey's product options under
  the page's sticky footer.
- In the speedrun-bench repository, `bench-app.yml`: when Speedrun Bench's sources change on
  its `main`, builds the app for an Android emulator and an iOS simulator and uploads both to
  that repository's `bench-app` pre-release, named after the sources' hash
  (`bench/app/bench.sh hash`). `bench.sh install <platform>` and the Journey workflow
  download the app matching the checkout instead of building it (no Node needed), and build
  it only when none matches. (Before the split, the release was this repository's: older
  commits still find their builds there.)
- `.github/workflows/bench-web.yml` (by hand): the web benchmark on Linux, every tool in
  Chrome and Firefox (`bench/web`).

The workflows check out the bench submodule (`submodules: true`), and pin Odin
(`ODIN_VERSION`) to the version speedrun is developed with.

## Run

Maestro flow files run as they are:

```
./speedrun test dev/flows/features.yaml
./speedrun test -p ios bench/app/flows/        # the benchmark app's suite, on a simulator
./speedrun test bench/flutter/flows/           # Flutter Bench's (bench/flutter/bench.sh build first)
./speedrun test bench/compose/flows/           # Compose Bench's (bench/compose/bench.sh build first)
```

Speedrun picks a connected Android device, else the one booted simulator; `--platform` and
`--device` (a serial or a simulator UDID) choose. On iOS it starts the agent's runner with
`xcodebuild test-without-building`, which takes 3–6 s, so the runner outlives the run: the
next run on that simulator reuses it and starts in ~0.2 s (a runner of an older build is
replaced). It stops after 10 idle minutes (`SPEEDRUN_IDLE_S`), or with
`./speedrun --stop-agent`. Apps are controlled with `xcrun simctl`.

### A drop-in for `maestro test`

`speedrun test` takes `maestro test`'s arguments, so `maestro test …` becomes
`speedrun test …` (global options such as `-p` and `--device` may come before `test`, as with
`maestro`). Ported from Maestro 2.11.0 and checked against it on the same flows:

- One flow file runs with the live view (`--no-ansi`/`--plain` for plain lines) and, when it
  fails, prints the debug output folder. Several files, folders, or any `--format` run as a
  suite: `Waiting for flows to complete...`, a `[Passed]`/`[Failed] name (time) (error)` line
  per flow, then `N/M Flows Passed in Xs` or `N/M Flows Failed`, exit status 1 on a failure.
- Folders and `config.yaml` (or `--config`): `flows` globs (default `*`, the top level; `**`
  for subfolders; `!` excludes), `includeTags`/`excludeTags` with `--include-tags` /
  `--exclude-tags`, `executionOrder` (`flowsOrder`, `continueOnFailure`), `testOutputDir`.
  Flows run in Maestro's order and its error messages are kept.
- `-e`, and the variables Maestro sets for every flow: `MAESTRO_FILENAME`,
  `MAESTRO_DEVICE_UDID`, `MAESTRO_SHARD_ID`, `MAESTRO_SHARD_INDEX`, `MAESTRO_*` from the shell.
- `--format junit|html|html-detailed` with `--output` and `--test-suite-name` (default
  `report.xml` / `report.html`), with flow `tags` and `properties` (`junitId`,
  `junitClassname`).
- The debug output: `~/.speedrun/tests/<yyyy-MM-dd_HHmmss>/<flow>/` with `commands.json`,
  `logs/speedrun.log`, on a failure `screenshots/final.png` and `logs/debug.log` (the end of
  the flow's trace, below; on iOS also `logs/ios-agent.log`, the end of the agent's log),
  and what `takeScreenshot` and
  `startRecording` write (`takeScreenshot/<path>.png`, `startRecording/<path>.mp4`, as in
  Maestro 2.11; a path leaving that folder is an error); `--debug-output`,
  `--flatten-debug-output`, `--test-output-dir` as in Maestro.
- `--shard-split N` / `--shard-all N` across connected devices (or `--device a,b`): one
  speedrun per device, `[shard N]` lines, a merged report and Maestro's summary box.
- `-c` / `--continuous`: reruns the flow when it or a flow it runs changes, or on Enter.

Web: `--headless`, `--screen-size`, `-p web`; flows that are all web flows run in the browser.
Accepted and ignored: `--api-url`, `--api-key`,
`--reinstall-driver`; `--analyze` (AI) says it is not supported; `--apple-team-id` (real iOS
devices) is an error. With several devices connected and no `--device`, Maestro asks which
one; speedrun takes a connected Android device, else the one booted simulator.

The latency breakdown (open the Settings app on the emulator first):

```
./speedrun --bench "Network & internet" 20
```

Run `--bench` with no target to list texts visible on the current screen. `./speedrun --help`
lists the options (`--port`, `--instrument`, `--plain`, `--timings`).

`--timings out.json` makes speedrun write its per-command record. With several devices
connected, `./speedrun --device <serial>` picks one.

The agent starts as the shell user (`adb push` to `/data/local/tmp/speedrun-agent-<crc>.apk`,
skipped when that build is already there, then `app_process`); if it cannot start, speedrun
prints why and falls back to the instrumentation. `--instrument` forces the instrumentation.
Agent logs: `adb logcat -s SpeedrunAgent`.

### Sessions (host/session.odin)

`speedrun session start` spawns `speedrun session serve` in its own session (perl's setsid, as
the iOS runner), which selects and starts the device as `speedrun test` does, keeps one
`Runner` for its lifetime, listens on a free localhost port, and writes
`~/.speedrun/session/session.json` (pid, port, a random token, app, device) once it serves;
`start` waits for that file. `do`, `look` and the other verbs are one TCP request each: a
length, then token, verb, the client's working directory and the payload, a line each; the
answer is a status byte, a length and the text the client prints. Requests are served one at
a time. `accept` times out every 30 s: the agent gets a ping (the iOS runner stops itself
after 10 idle minutes), and the session ends after `SPEEDRUN_SESSION_IDLE_S` (3600) without
requests. Before a `do` or `look`, a ping that fails starts the agent again and reconnects.
`device_start` refuses a device a session holds (`session_conflict`): a test run there would
stop Android's agent, or wait on iOS's (one client at a time).

- `do`: each argument is a command (or a `- ` list), refs replaced first, wrapped as a flow
  (`appId` from `--app`) and parsed with `load_flow_text` into the session's memory (commands
  keep strings of their text: env keys, the regex cache's keys, which `compile` now clones).
  The commands run through `run_list` with a silent view; `last_interaction` is reset first,
  so the lookup's 17 s are not spent by the time between requests. A launch's wait for the
  app's UI (`pay_due`, factored out of `exec`) is paid before the screen is read, and a screen
  with nothing on it yet is read again for up to 5 s (React Native's first render after a
  cold launch).
- The listing (`screen_elements`): kept nodes in pre-order, on screen; left out: window roots,
  iOS scroll indicators, status-bar windows (thin windows along an edge), the keyboard (one
  line: Android's IME window, iOS's `Keyboard` element). A node earns a line with its own
  text, as a field, as something to tap (Android's clickable flag; iOS's buttons, cells,
  links, controls; labelled with its inner texts when it has none), or with an id that is
  not one of Android's layout ids (`pkg:id/name`). Ids are shown when unique on screen. A
  text its nearest listed container already says, or an icon glyph (no letter or digit)
  inside one, is left out: React Native repeats a button's label in a text inside it. On the
  Settings app's home screen (Android) this took 63 lines down to 11, on Speedrun Bench's
  sign-in 8.
- Refs: keyed by the element's id, else its class and label, and its rank among equal keys,
  so a button keeps its ref while it goes from disabled to enabled, or a field while it is
  typed into. Each ref stands for two selectors, computed against the read that listed it
  with the real selector code (`apply`): to act (id, else text, alone when its first match
  is the element or a node inside it, as a text selector takes the deepest match; else with
  an index; else the element's center as a point) and to check (id and text together, when
  the element has both and is not a field). A ref not on the last screen read is an error,
  not a 17 s lookup.
- What changed: by ref against the last screen, `+`, `~`, `-`; the whole screen when most of
  it is new.
- The recording: each command that passed, refs resolved. When a `look` showed new
  elements since the last `do` ended (the app changed by itself) and the next command does not
  wait for an element (`waits_for_element`: taps, assertions, scrolls, copyTextFrom), an
  `assertVisible` on one of them is recorded first, a focused field preferred, then one with
  an id. Without it, a recorded sign-in typed its code before the code screen came (the
  session had waited while the agent looked).

### MCP (host/mcp.odin)

`speedrun mcp` is a Model Context Protocol server on stdio: JSON-RPC 2.0, a message per line
(`initialize`, `ping`, `tools/list`, `tools/call`; notifications get no answer). Its tools are
thin calls to the session client (`start_session`, `session_request`), which return their
text instead of printing it (stdout is the protocol's channel; the session process gets
/dev/null as stdin, not the client's pipe). A look with a screenshot sends the PNG inline as
an image. JSON is built by concatenation (`fmt` reads a `{` as an argument index); ids are
parsed as integers so they are echoed as sent. The tool descriptions go to the model with
every request: they stay short (~1.9 KB for the 7 tools).

## What the output means

1. **Transport round trip** — the floor cost of any command. Expect well under 1 ms.
2. **Tree fetch** — device-side tree walk plus transfer and decode. Compare with the
   baseline `uiautomator dump` average printed earlier.
3. **Step loop**
   - *FIND target on device* — locating the target after the previous screen settled.
     *TREE fallbacks* counts the rounds where `FIND` brought back no visible exact match and
     the full tree was read instead (e.g. text an app sets only through an accessibility
     delegate, which `FIND` cannot see).
   - *UI finished changing* — when the app actually stopped changing after the tap.
     This is the app's time, not the tool's.
   - *settle declared* — when the agent concluded it was settled. The gap to the line above
     is pure detection overhead.
   - *WHOLE STEP* — the number to put in the pitch.
4. **Flows** (`speedrun test`) — printed like `maestro test`. In a terminal, the live view: the
   whole flow as a list (🔲 pending, ⏳ running, ✅ done, ⚠️ warned, ⚪️ skipped, ❌ failed),
   redrawn in place, with the commands of a running repeat, retry or sub-flow nested under
   it and each finished command's time on the right. A flow longer than the terminal shows a
   window around the running command. When the output is piped, or with `--plain`, it is
   Maestro's plain format (`Tap on "X"... COMPLETED`) plus the time. Either way the run ends
   with the total and how many hierarchy reads it took. A failed lookup or assertion prints
   the windows and texts of the last read (below the view in live mode). `SPEEDRUN_DEBUG=1`
   prints every hierarchy read and shell command with its time (and implies `--plain`).
   Without it the same lines are kept, for a failed flow's `logs/debug.log` (`note`, the
   trace: a zip of the debug output is what a user sends, and a rerun with the variable may
   not fail): the last 1500, each with the local time (as the agent's NSLog lines), plus
   each command's start and end. A read is kept only when what the screen says changed
   (texts, kinds, ids), with the count of reads since: a minute's wait is one line. Its line
   gives the first 10 texts, then (`new:`) those the last read line did not have, wherever
   they are: an error by a button at the bottom of the screen. A change of texts alone is
   kept once a second at most (a ticker would fill the trace), but every one in the 2 s after
   an action: a message the app shows for a moment before going back to a screen (a review
   screen that closed after its confirm button, the screen before it back). Taps note their
   point and what lies there, settles their result.

## Maestro flow files

The runner reads Maestro 2.11.0 syntax and follows Maestro's semantics, taken from its
source: how selectors match, which element wins, lookup timeouts and when they restart,
conditions, env scopes, gesture coordinates and key codes. It is strict: an unknown command
or field is an error, like in Maestro, and so is a Maestro command or field it does not
implement yet. A flow that loads therefore runs as written; nothing is skipped silently.
As in Maestro, `appId` does not open the app: a flow that needs it fresh starts with
`- launchApp`.

Supported:

- Config: `appId`, `name`, `env`, `onFlowStart`, `onFlowComplete` (other keys are ignored,
  as Maestro keeps them as metadata).
- Commands: `launchApp` (`appId`, `clearState`, `clearKeychain`, `stopApp`, `permissions`,
  `arguments`), `stopApp`, `killApp`, `clearState`, `setPermissions`, `tapOn`, `doubleTapOn`,
  `longPressOn`, `assertVisible`, `assertNotVisible`, `extendedWaitUntil`, `inputText`,
  `inputRandomText`/`Number`/`Email`/`PersonName`/`CityName`/`CountryName`/`ColorName`,
  `eraseText`, `hideKeyboard`, `back`, `pressKey`, `scroll`, `scrollUntilVisible`, `swipe`
  (direction, from an element, start/end in pixels or percent), `waitForAnimationToEnd`,
  `openLink` (`browser`, `autoVerify`), `takeScreenshot` (`cropOn`), `assertScreenshot`
  (`thresholdPercentage`, `cropOn`), `startRecording`, `stopRecording`, `addMedia`,
  `setLocation`, `travel`, `setOrientation`, `setDarkMode`, `toggleDarkMode`,
  `assertDarkMode`, `assertLightMode`, `setAirplaneMode`, `toggleAirplaneMode`,
  `clearKeychain` (a no-op on Android), `runFlow` (file or commands, `when`, `env`),
  `repeat` (`times`, `while`), `retry`, `evalScript`, `runScript` (`file`, `env`, `when`),
  `assertTrue`, `copyTextFrom`, `setClipboard`, `pasteText`, and the legacy `action: back`
  (and its other words). Every command takes `label` and `optional`.
- Selectors: `text` and `id` (case-insensitive regexes over the whole value; text also
  matches hint, content description and error; id also matches after the `/`), `index`,
  `enabled`, `selected`, `checked`, `focused`, `width`/`height`/`tolerance`, `below`,
  `above`, `leftOf`, `rightOf`, `containsChild`, `containsDescendants`, `childOf`, `traits`
  (`text`, `square`, `long-text`); on taps also `point`, `repeat`, `delay`,
  `retryTapIfNoChange`, `waitToSettleTimeoutMs`, `waitUntilVisible`.
- Conditions: `visible`, `notVisible`, `platform`, `true`.
- Env: `-e KEY=VALUE`, `MAESTRO_*` shell variables and `MAESTRO_FILENAME`, then the flow's
  `env:`, which wins (Maestro's order); sub-flows get their own scope, with the caller's
  `env:` defined before the file's own. The values of one `env:` are evaluated before any is
  defined, so they do not see each other. A default that `-e` can override is written as in
  Maestro: `env: { TIMES: ${TIMES || 1} }`.
- JavaScript, as Maestro runs it on GraalJS, here on QuickJS-ng (one engine per flow):
  `${...}` anywhere in a command is a script whose value replaces it (`\${...}` stays as
  written); each command's scripts run once, before it does. Undeclared names are
  `undefined`, env variables are global strings, a script's own variables and globals do not
  outlive it; `output` and `maestro` (`platform`, `copiedText`) do. Also `json()`,
  `relativePoint()`, `console.log` (its lines show under the command, in `--plain` output
  too) and `http.get/post/put/delete/request` with okhttp's rules (`headers`, a string
  `body`, `multipartForm`; the reply's `ok`, `status`, `body`, lowercased `headers`), sent
  through `curl`. `faker` has Datafaker's common providers (`name`, `internet`, `address`,
  `number`, `lorem`, `text`, `phoneNumber`, `color`, `company`, `bool`), with its English
  word lists; another provider or method fails the command, naming the call. `inputRandom*`
  draw from the same generators.
- `Intl.DateTimeFormat` and Date's `toLocaleString`, `toLocaleDateString` and
  `toLocaleTimeString` (issue #32) give GraalJS 24.2's text, which ICU 76 makes. `prelude.js`
  does what GraalJS does with ICU: a skeleton from the options ("yMMMMd"), the pattern ICU's
  DateTimePatternGenerator picks for it from the locale's patterns (that generator is ported
  in `prelude.js`, its choices and adjustments as ICU4J 76 makes them), the date and time
  styles' patterns, then the pattern formatted with the locale's names (months in their
  format and stand-alone forms, weekdays, eras, AM/PM, flexible day periods) and time zone
  names (metazones as ICU maps zones to them). The data is ICU's own, `js/intl/data.json`
  (270 KB: 332 locales of 36 languages, each stored as its differences from a related one),
  which the engine hands the prelude when a script first formats a date (4 ms, then nothing).
  `dev/intl/generate.sh` writes it with `dev/intl/IntlData.java` and ICU4J 76.1, reading the
  generator's own tables by reflection, so the port picks from exactly what ICU has. Left
  out: languages whose dates use other digits or calendars, generic zone names and long zone
  names but in English (they would add 500 KB). Checked against GraalJS 24.2 on 260,000
  dates, option sets, locales and zones: the same text, but for what is left out and where
  its time zone data is older than the computer's. `dev/flows/web/intl.yaml` keeps a sample.
- YAML as Maestro's parser reads it: a plain (unquoted) value containing `: ` is an error
  ("mapping values are not allowed here"); quote it.

Not supported (an error naming it): AI commands, and `startRecording` in web flows.

`openLink` marks its action (MARK) before opening the link, as `launchApp` does: else its
settle measured from the step before, often a minute earlier, and ended at once on the screen
from before the link (issue #21: assertions passed on it, links were lost in an Expo dev
client's reload, a scroll dragged a list before its screen showed).

`openLink: autoVerify` on Android picks the flow's app in the "Open with" dialog by its name,
as Maestro does; the agent reads that name on the device (the app's label in the device's
language) where Maestro pulls and parses the APK. Then Chrome's first-run screens.

`openLink` on Android runs `am start -a android.intent.action.VIEW -d "<link>"` with the link
in double quotes, unescaped (issue #29): a link with a space is one argument,
and flows append `am start`'s arguments after it (`<link>" -f 0x10008000 -d "<link>`, the
flags a notification's tap starts an activity with). A link with none of `` "$`\`` and no
space goes through the agent's `SHELL` (no shell, same result); any other through adb's.

On iOS (simulators), the same commands run, with Maestro's iOS behavior: `back` does nothing
(use the navigation bar's `BackButton`), `killApp` is `stopApp`, only ENTER, BACKSPACE, HOME and
LOCK keys act, and the hierarchy is the foreground app plus the status bars with Maestro's
attribute mapping; `clearState` empties the app's folders (Maestro reinstalls it); `hideKeyboard` swipes as
Maestro's does (a Flutter app's: its Done key); airplane mode does nothing (no simulator has it). Permissions (`launchApp`
grants all by default, as in Maestro) are written to the simulator's privacy database the
way Maestro's `applesimutils` does, so neither is needed; location goes through
`simctl privacy`. A Photos row is written with `auth_version` 2 from iOS 26 on, as the
system's prompt writes it: iOS 26 and 27 ask again for a row of version 1, whatever it grants
(issue #31), and iOS 26's `simctl privacy grant photos` writes 1, which does not take either.
Contacts and Calendar take 2 from iOS 27 on, as its simctl writes them (either version
works); every other service 1. The notification-permission alert is answered as Maestro's runner does: a
read that shows it taps Allow or Don't Allow, after the last permissions given (a flow's
`notifications:`, else `all:`, `allow` by default with `launchApp`); reads come from SpringBoard
while it is the only active app, so the alert is in the hierarchy, as in Maestro. Not yet:
real devices; Safari web views and cross-process window offsets are not
added to the hierarchy. How differs from
Maestro's runner: settle is XCTest's quiescence checked against the screen instead of
comparing screenshots, and after the first character the rest of the text is typed as soon as
the field shows it, at 100 characters per second (Maestro: a fixed 0.5 s pause, then 30). A
field that does not expose its value (React Native groups it with its label) gets Maestro's
pacing. Typed into an empty field, the text is watched until the field shows it: a React
Native field whose value the app sets from its state took the keys out of order once on CI's
simulator, its JavaScript behind them ("sneaker" read "sakerne"). The same characters in
another order are deleted and typed again a key at a time, each once the last one shows (a
forced test: ~3 s for 7 keys), until the field keeps the text for 0.5 s (twice at most). The
delete is ⌘A then one delete: the app's state can leave the cursor inside the text (CI read
"sakerne" with it before "ne"; deletes from there left "ne", and the text typed again went in
front of it: "sneakerne"). The watch ends at once on a character the text does not have
(a format, capitals), and on a field still reading empty once the keys are confirmed (one
showing its placeholder); it cost the other typing steps nothing measurable. `eraseText` sends no more deletes than the focused field holds characters (its
value's length, the placeholder's while it shows one) and none to an empty field.
`swipe` and `scroll` are Maestro's exactly: a touch that glides over the duration and lifts
still moving, so the content flings on, and how far it goes depends on that.
`scrollUntilVisible` drags without a fling instead: fast, then its last 40 points at 200
points per second, so the content stops as the touch lifts (a flinging swipe moves it
farther, but drifts for ~2 s that a settle would wait out).
Apps that `launchApp` starts run their UIKit animations 10 times faster, the counterpart of
Android's animations being off: speedrun launches them with UIKit's
`UIAnimationDragCoefficient` at 0.1 (the setting behind the simulator's Slow Animations,
which uses 10) and the `UIKit/UIPreferences` feature flag under which UIKit reads it
(`SIMCTL_CHILD_FEATUREFLAGS_ENABLED`, added to any flags already set). A flow's own
`UIAnimationDragCoefficient` launch argument (1: normal speed) wins. A tap that pushes a
screen or brings up the keyboard settles in about half the time; scrolling momentum and React Native's
JavaScript-driven animations are not UIKit animations and keep their speed, and apps opened
another way (`openLink`, the system) run at normal speed.
With `--animations off`, the simulator's Reduce Motion is on while flows run
(`ios_motion_start`): React Native's and Reanimated's animations then end at once, the bulk of
an iOS run's animation time once UIKit's run 10x faster. It was the default in 0.1.11 only:
an app laid itself out differently with it (a banner over other content), so it is opt-in. The app reads it when it starts, so it is set before each `launchApp` when it
differs; `device_stop` (the run's end, Ctrl-C included) puts back what it was. The value is
read from the simulator's preferences file
(`data/Library/Preferences/com.apple.Accessibility.plist`, 18 ms; `defaults read` through
`simctl spawn` takes ~450 ms) and written with `simctl spawn ... defaults write` (~340 ms) in
the background while `launchApp` clears the app and grants its permissions. A flow's own
`UIAnimationDragCoefficient` keeps it as it was.
maestro-runner turns it on too, and leaves it on: that is how it was found (our iOS numbers
of an afternoon had been measured with it on). Speedrun Bench on iOS, off then on: the suite
684 s to 599 s (wall clock), the animations flow 72 s to 65 s, eight animated scenes 25.4 s
to 21.4 s, the journey 29.7 s to 28.4 s, the Settings app (native) unchanged. Since v0.2.1's
lookup fixes (a change away from the element not waited for, no second read) the gap is
small: the suite 585 s to 573 s, the journey 26.6 s to 25.5 s (2026-10-29).

Known differences in how, not what:

- Hierarchy reads take 6–40 ms instead of hundreds, so lookups poll far more often within
  the same timeouts (17 s, 7 s optional, minus the time since the last interaction). A
  lookup that must find its element (an assertion's or a tap's, not optional) looks for at
  least 1 s (`LOOKUP_FLOOR_MS`, issue #27): with no time left, its one ~10 ms read caught a
  screen drawing once more after its data came. It costs time only when the element is not
  there.
- Settle is the agent's (window switches, accessibility events, idle probe), not
  screenshot or hierarchy comparison; Maestro's extra settle before each tap is not repeated.
- `launchApp` (and `setPermissions` with `all`) grants or revokes only the app's runtime
  permissions not yet in that state. Maestro runs `pm grant`/`revoke` for every permission
  in the manifest; only runtime ones can change, so the end state is the same.
- Android without Maestro's driver app: launch `arguments` are typed intent extras on
  `am start`; `setLocation`/`travel` use the shell's test location providers (gps, network,
  fused; Android 12+, the emulator's GPS before), sent again every 2 s while the flow runs;
  `addMedia` copies to `Pictures`/`Movies` and runs the media scanner.
- `launchApp` returns once the app is asked to start, as Maestro's does (`am start`,
  `simctl launch`). The next command that reads or touches the screen waits for the app's
  UI (Android: a window of the app whose root can be read, op 17 LAUNCHED), then settles;
  commands that do not (permissions, location, scripts) run while the app starts. Maestro
  does not wait: a `scrollUntilVisible` right after a slow launch swiped on the home
  screen.
- A tap whose element is still there afterwards, unchanged, moved and on the same screen
  (same containers, most of its window's texts) missed it, and is tapped again where it is
  now (an app laying out after it looked settled). A screen the tap opened can repeat the
  tapped text elsewhere, as iOS titles a pushed screen with the row that opened it: that is
  no miss.
- Android: a tap after which the screen holds the same elements saying the same (class,
  text, description, id and flags, not where they are: a ticker moves on every read) waits
  for a change until 1 s after the tap, then settles again. React Native runs a press on its
  JavaScript thread, and a busy one (a screen that just came in) runs it later, the main
  thread idle: anything drawn right after the tap ended the settle in ~50-130 ms, before
  the press ran, and the next tap landed on the screen the press was about to change (on CI:
  a second Back on the closing cart screen, which React Navigation ignores, or a tab under a
  closing modal). In 8 CI runs it waited 3 times, the screen
  changing 0.2-1.2 s after the tap; Speedrun Bench's suite never triggers it. Taps on fields
  are left out (focusing needs no JavaScript).
- After `inputText` and `eraseText`, a screen that shows no change is taken as settled after
  300 ms (1 s after taps): the keys have been delivered by then (on iOS the settle concludes
  only once testmanagerd has confirmed them), and a field that does not expose its text
  (React Native) shows none. On iOS the keyboard's suggestion bar is left out of what a
  settle compares: it updates on its own a few hundred ms after each key (reads include it).
- On iOS, element bounds are cut to the scroll views, tables and collection views around
  them, as Android's accessibility bounds are; XCUITest frames are not (Maestro uses them as
  they are). A list header scrolled above the list's top edge kept a frame on screen:
  `scrollUntilVisible` stopped and the tap landed outside the list (Ignite's
  `FavoritePodcast` after drags that stop where they lift; flings bounced to the exact top).
- `longPressOn` holds past the app's long-press delay instead of Maestro's 3 s: 500 ms (iOS's
  recognizers, React Native, Flutter) or Android's `long_press_timeout` setting (400 ms by
  default, 1.5 s at most), whichever is longer, plus 700 ms; `SPEEDRUN_LONG_PRESS_MS`
  overrides it (300 ms of margin was too little for an app's own 800 ms delay). A React
  Native favorite toggle went from 3.3 s to ~1.4 s.
- `scrollUntilVisible` checks that nothing is drawn over the element's center (a node later
  in the tree, outside its subtree and outside any other scroll view, smaller than half the
  screen: a sticky footer, iOS 26's floating search bar) and drags it just clear: up past a
  bar in the screen's bottom half, down past one in its top half; after two such drags it
  stops checking (a closed side drawer that Android still places on screen covered every row
  of an Ignite list).
- A tap makes the same check (on iOS, the hit test confirms it: its tree is ordered by
  place on screen), and an element something fixed covers (outside the list around it: a
  sticky footer, the keyboard) is dragged just clear by that list, the nearest that scrolls
  the cover's way, then found again; up to two drags, while it moves. A drag can move the
  list less than the finger (half of a short one on Speedrun Bench's product page, on
  Android): the second goes as much farther. Still covered (the keyboard over a screen that
  does not scroll), it is tapped in the middle of the largest part that shows, unless that
  is a sliver (under a 60th of the screen's width) or under something else. On Android, one
  the keyboard hides all of is found again once the keyboard is hidden (hideKeyboard's BACK
  and wait), then tapped: a dialog whose field takes the focus as it opens, its buttons under
  the keyboard (a team's CI: the tap at the center opened Gboard's clipboard, the dialog
  stayed). Compose Bench's form checks it on Api35 with a full-width dialog
  whose window stays put for the keyboard (a Material AlertDialog moves out of its way). There
  Compose leaves out of the tree what the keyboard covers all of (a button's text, a whole
  button: not found at all), so the check has Cancel's top edge show above the keyboard, its
  center under it; the team's app listed its button though the keyboard covered all of it.
  Else at its center, as before. A tap on an element of the app's goes as
  `TAP_OFF_KEYBOARD`: the agent does not make it when the keyboard takes touches at its point
  by then (its window's touchable region), and the tap finds its element again, once. A sheet
  that focuses its field as it opens brought the keyboard up while a tap in it waited for the
  sheet's window transition (a team's slow emulator: the tap on a link at the sheet's foot,
  found before the keyboard came, landed on it). On a 320x640 emulator (CI's default), the journey's size and quantity
  taps hit the product page's footer, and the sign-in's Next the keyboard; they now pass.
  A cover inside the same list (an OTP field's digit boxes drawn over its hidden input)
  moves with the element: no drag, the center. On Android a node within the element's frame,
  in its window and in every list it is in, is part of it, not a cover (`part_of`): the
  accessibility tree can list a view's children after it rather than under it, and a React
  Native footer's own button was taken for a cover, the tap going to the footer's padding
  (issue #21). A sticky footer over a row is outside the row's list, the keyboard in another
  window. iOS and the web have a hit test for it (`reaches`).
- While its drags move the content, `scrollUntilVisible` stops on an element only once it
  shows as much as asked (`visibility`), and drags an element its list cuts on the side it
  comes in from (iOS) just far enough to bring it all in, a margin past the list's edge or
  past a bar over that edge. iOS 26 Settings' "Developer" row came in as a 7-point sliver
  inside the bottom toolbar: settled on, it was taken as covered, and the clearing drag,
  which compared the toolbar with the sliver's middle, went the wrong way, back off screen
  (a third drag; 2.5 s for the scroll, 1.4–1.8 s now). A full stride also pulls a list that
  ends just after the element past its end, and its bounce costs the settle ~0.1–0.4 s.
- Sideways, `scrollUntilVisible` drags across the list the element is in (iOS keeps an
  element its list has scrolled away in the hierarchy, with its frame), else across a list
  that scrolls sideways (Android's `HorizontalScrollView` and `ViewPager`, or items side by
  side; on iOS, content past a scroll view's left or right edge), the one under the screen's
  center first, and only then across the center, where Maestro drags; a drag that moves
  nothing moves on to the next. Its drags run from 90% of the screen's width, or a margin
  inside the list, to 10%: a drag that does not fling moves a list by its length, and a
  paging list turns the page only past half of it. Speedrun Bench's card list, above the
  center, failed after 20 s of drags that moved nothing; its card 25 now takes 9 drags,
  5.9 s on iOS, 1.7 s on Android (a `repeat` of flinging `swipe`s on the list: 37 s on
  iOS; the drag flow went from 74 s to 41 s on iOS, 40 s to 23 s on Android). Its
  onboarding pager sprang back after each drag of 40% on iOS; on Android two pages took
  5.6 s, now 1.2 s.
- iOS: after each drag, `scrollUntilVisible` waits for the content to come to rest before the
  next: two reads in a row with the same `scroll_signature` (the texts and positions along the
  drag's axis of the nodes in the scroll view under the drag: a shimmer's sweep or a ticker,
  across the axis, leave it alone), the list not empty, for up to 5 more reads or 3 s (a
  slow device's read takes up to 2 s). No settle: it would also wait out the scroll
  indicator fading, ~1 s a drag. A drag that moved nothing (the signature as before it) waits
  for the screen to change, up to 2 s, before the next: a list still loading (shimmer
  placeholders, which a drag pulls and which spring back) was dragged a dozen times on a
  tester's iOS app, each springing back read as progress; now it is dragged once and the
  scroll resumes when the content comes.
- iOS, up and down: a drag starts 70% of the way into the list under the screen's center
  from the edge it heads to (`drag_start`), not at the center: 1.4x as far a drag. The extra
  read per drag cost the feed's scroll to post 25 5 s (14.5 s to 19.5 s); with the longer
  drags it takes 14 drags instead of 19, ~16 s, and the journey's scroll to row 60 3.7 s
  (6.3 s). `centerElement` drags just as far as brings the element to the screen's center (at
  most a stride): a whole stride, once longer, carried a product on the grid's third row past
  the center and off screen, and the scroll went on to the list's end.
- Up and down, a drag that moved nothing is placed again, from the screen's center, on the
  screen as read then (issue #25). Android's display size is the device's (`wm size`, read
  once a run), turned as the window roots are: the roots' extent, used before, came out as a
  dialog's when a read had the dialog's window without the app's (a touch-modal window leaves
  the windows under it out of the accessibility list), and a scroll made as the dialog closed
  dragged from the middle of that, 963 px down on Api35's 2340 (Compose Bench's Booking, its
  summary pinned above the list: nothing scrolled for 20 s).
- Android scroll on a slow emulator (open): with CI's software rendering, a React Native list
  can read blank right after a drag, and some drags fling (rows 77 to 123 in one drag),
  carrying the row looked for out of sight. Tried, each run alternated with the current code
  on the same emulator (software rendering, as CI): no drag on a list that reads empty (3 of
  5 passed, the current code 14 of 15 over three rounds), a rest check and backtracking after
  a jump (2 of 5), 150 ms drags (5 of 5 but 3-4x slower), a real-time hold before the lift
  (worse). The Journey workflow gives the emulator the runner's 4 cores and 4 GB instead.
  It still flung on CI (rows 23 to 149, 43 to 97 in one drag; reads took 1-3.6 s), in 2
  of 2 runs on 2026-10-28: Android's up and down drags now end with a CANCEL instead of a
  lift (see `SWIPE` under the agent), which no scroll view flings on; sideways ones still
  lift, for a paging list to snap (the onboarding carousel did not turn a page on a
  CANCEL: "Page 1 of 3" never showed). A local emulator with software
  rendering flung once in 159 drags with the lift, 0 in 164 with the CANCEL; load in the
  guest (busy loops) did not slow the app's reads, and pausing qemu in slices stalled the
  app's start.
- Android keeps its scroll as before (`watched`: the whole screen's hash; no wait for rest,
  none for a list loading, drags from the center). With the iOS waits, a settle after each
  drag, and with longer drags too, the long list of Speedrun Bench flung now and then on an
  emulator starved of memory (row 105 to 239 in one drag, past row 120), where the previous
  code, alternated with it run for run, found the row every time; not understood yet. CI's
  emulator (reads ~1 s right after a drag) once overshot the same way with the previous code
  (row 60, ended on row 484): an open issue.
- On Android a sticky section header counts as a cover: the tree orders a list's children by
  place, not as drawn, so a header comes before the rows it is drawn over and the later-node
  rule missed it. A cell of the element's vertical list (list, content view, cells) before
  the element's own cell, at its center and as wide as it, overlaps it, which rows do not.
  Longer drags (tried on Android, kept on iOS) stopped a scroll up with "Row 3" under
  "Section A", and the tap picked the header. Views inside the element's own cell (a card's background) and lists that scroll
  sideways (cells that overlap a little) do not count.
- While its drags move the content, an element partly shown that moved since the previous
  read is read again (for up to a second after the drag), not dragged on: the list moves on
  its own, a page snapping into place, a bounce off the list's end, and a drag stops it
  there and carries it past the element. Two pages of the onboarding pager took 7 drags and
  4.8 s (each of the last ones pulled the list past its end), now 2 and 1.6 s.
- A lookup that had to wait for its element settles once it shows, then finds it again: an
  element enters the hierarchy at its final place while it may still slide in (Stripe's
  payment sheet, presented once its SDK has loaded), and a tap then hits what is behind.
- On iOS, an element found at once on a screen that changed after the last settle (the
  agent's `unsettled` byte: a popup coming up just after it) is settled first, unless nothing
  on the element is new since the read before (`untouched`: no node over it with another
  frame, kind or text). A popup over it, a screen sliding in, the element moving: all are on
  it. A change elsewhere is not waited for: Speedrun Bench's feed grows a banner 2.7 s after
  it opens, and a tap on the tab bar then waited 1.2 s for it (the agent benchmark,
  bench/agents).
- The next lookup, and a session's answer after a command, take the last read when nothing
  was asked of the agent since and it is under 300 ms old (`screen_current`): after a tap,
  the step's own read is the screen it settled on, and a second one costs ~200 ms on a busy
  iOS screen (the settle's last snapshot is served once). Together with the above: the agent
  benchmark's iOS run at normal animation speed 13.2 s -> 11.3 s, the iOS suite 684 s ->
  588 s (Reduce Motion off).
- A tap waits for a disabled element to turn on (`.Enabled` not in its flags), up to 3 s
  (`DISABLED_WAIT_MS`, within the lookup's time), then taps anyway: a tap on Speedrun
  Bench's delayed button (enabled 1.5 s after its screen opens) did nothing, and "Taps: 3"
  became "Taps: 2" whenever the steps before were quick. A selector that names the state
  (`enabled: false`) taps at once. Reads are 100 ms apart (on iOS a read takes the app's
  main thread). The wait was the lookup's 17 s at first: a flow that taps a button that
  stays off, to check that nothing happens (Speedrun Bench's selectors flow), waited all of
  it, where Maestro taps at once.
- A tap waits while a loading overlay covers its element. Apps draw one over a screen while it
  loads, see-through and fading in and out, with a spinner: the element shows through and
  stays in the hierarchy, but the overlay takes the tap, the settle does not wait for the
  spinner (an endless animation), and the fade shows nowhere (the hierarchy has no opacity;
  iOS drops a view once it is fully transparent). On iOS, before every tap, the agent asks
  what a touch at the element's center reaches (HIT: the accessibility hit test XCTest's
  isHittable uses, ~6 ms; it follows UIKit's touch routing, so a view from 1% opacity up
  counts), and the overlay takes the tap when that is neither the element, inside it, nor one
  of its containers. An overlay fading in takes touches before the tree lists it, spinner and
  all (CI lost a digit of Speedrun Bench's PIN to one): the hit then reaches an element the
  last read lacks, and HIT returns its frame, asked of the app (XCAXClient_iOS
  `attributesForElement:attributes:error:` with XCTest's `XC_kAXXCAttributeFrame`, ~2 ms).
  Within the element's frame, it is a part the tree leaves out (most of these: a React Native
  button's text); anything else is a cover, waited for up to 1.5 s when no spinner shows.
  Something the tree lists over the element (a toast, a sticky header) is left to
  uncovered_point, which taps the part that shows. The tree
  cannot tell: iOS orders siblings by their place on screen, not as drawn (an overlay from a
  screen's top edge comes before content below a padding), and reports a spinner at its own
  size whatever its view's (`flex: 1`). Android orders its tree by place on screen too, but
  its parents are the views' own: there the overlay is a node over the element's center,
  outside it and not one of its containers, that is a spinner or holds one. Once the overlay
  is gone, the screen settles and the element is found again; after the lookup's time (17 s)
  the tap goes ahead anyway. A payment app's amount keypad lost its first digit this way
  (v0.1.5 relied on the tree's order on both platforms, and missed it; v0.1.6 still did on
  Android); Speedrun Bench's PIN screen loads under such an overlay for 1.5 s. Maestro waits out
  the spinner (its screenshots change). Assertions still see the element, as Maestro's do.
- iOS: a tap in a system sheet or alert (another process's view, "Save Password?") that
  changes nothing is tapped again, up to 3 times: such sheets ignore touches while they
  present, and their buttons always act.
- iOS `doubleTapOn` (and tapOn's `repeat`) is one event record with a finger per tap, at
  least 200 ms apart (agent op 23 TAPS): one record per tap waits ~230 ms for testmanagerd;
  a second press on one path, and XCTest's own doubleTap, land as one tap in React Native.
  Each of those touches is held 100 ms: 10 ms ones missed double taps and repeats.
- An iOS tap is a touch held 10 ms (100 ms, then 20 ms before). React Native gives a touch to
  the scroll view around it when a scroll event comes while it is down, even from a nested
  scroll view: a carousel paging itself every 2.5 s cancelled a press on a button beside it
  (3 taps in 40 at 100 ms; Speedrun Bench's product page, every run of a flow tapping + and −
  there), as it does for a person. Within a display frame, no scroll event comes between the
  touch's start and end: 20 ms lost 1 tap in 30 on + and − (and failed the journey on CI's
  slower simulator), 10 ms none in 576. But UIKit's controls need the touch to span a frame:
  a UISwitch never toggled at 12 ms, once in 6 at 15 ms, always from 17 ms. So a switch,
  toggle or checkbox, an element type speedrun does not name (sliders, steppers, segmented
  controls), a system sheet's or alert's button, and a tap at a point (its target unknown)
  are held 20 ms (PRESS). Shorter than 100 ms also makes a tap ~100 ms faster.
- iOS: the agent lowers XCTest's accessibility timeout, how long a snapshot may wait for the
  app, to 2 s (~15 s by default; `_setAXTimeout:error:` on XCUIDevice's accessibility
  interface in Xcode 27, `setAXTimeout:` elsewhere, the setting Appium's WebDriverAgent
  exposes as snapshotTimeout). On CI's simulator one read, in the screen transition after a
  PIN's last key, took 14 s, and the 2 s toast it was to see came and went. A snapshot that
  fails while the app is in the foreground is tried again until one succeeds, for up to 20 s,
  before SpringBoard's (the fallback for an app being relaunched): with three tries at most,
  an app whose main thread was blocked ~2 s at a time on CI failed them all, the read threw,
  and the agent closed the connection ("agent connection lost").
- iOS: a snapshot of the app with no text under the application (no label, title, value,
  identifier or placeholder) for 2 s is read again through a new `XCUIApplication`, used
  from then on if it has text, and logged (`speedrun: empty read of …` in the agent's log,
  then every 5 s while it lasts): the app's state, the pid XCTest has for it, the
  snapshot's nodes (kinds and frames), what the accessibility hit test reaches at four
  points, the apps XCTest lists as active with their pids, and what SpringBoard and the
  other active apps hold. A user's CI read no text in the app for a minute, twice, with iOS
  26's "Save Password?" sheet over a busy React Native screen (the second of two the app
  shows after sign-in; the first read whole), and XCTest's log had no "Requesting snapshot
  of accessibility hierarchy" line in that time. The first version of this checked for no
  nodes at all and never fired there: a failure's `screen:` line lists only the roots, so
  the app had nodes, none with text. The 2 s keep launch screens and transitions out. Not
  reproduced: Safari's sheet, dismissed early or late, and an app blocking its main thread
  for 6 s all read whole. Speedrun Bench never reads without text past its launch.
- A lost connection to the agent (it crashed, was killed, or closed the connection when an
  operation threw) is made again, and the command that saw it runs again, twice per flow at
  most (`run_list`, `reconnect`). `device_restart` connects again when the agent answers a
  new connection within 5 s, else starts it again (iOS: a new runner, even one this run
  reused). A sub-flow or a repeat is not run again: its own commands are. CI's iOS
  simulator once lost the connection 3 s into the journey, after a first read that took
  41 s (1 s in other runs). A failed iOS flow's debug output has the end of the runner's log
  (`logs/ios-agent.log`: xcodebuild's output, the agent's NSLog lines, a crash; its last 400
  lines, a run of XCTest's lines that differ only in their time kept as the first and a
  count: one per snapshot, they made the 400 lines 22 s), and after a
  reconnect the end of the one before the restart (`logs/ios-agent-before-restart.log`:
  `ios_start` keeps it as `speedrun-ios-runner-<port>.prev.log`).
- iOS: an issue XCTest records inside its own calls (an automation failure: "Failed to get
  matching snapshot", or an accessibility error such as `kAXErrorIPCTimeout`: "Failed to get
  system application") ends the test, whatever `continueAfterFailure` says; an `XCTFail`
  does not. The test is the agent: CI's iOS journey failed this way in 3 runs of 12 (a busy
  just-booted simulator), the restart took 30-70 s and met the same errors. The agent's test
  overrides `record(_:)` to log issues instead (`XCTest issue (not recorded)`), and each
  request fails on its own. The agent's ISSUE op (52) makes XCTest record one, to check it.
- Emulators before 37.2.13 leak host memory each time a guest process exits (issue
  568480829): measured on 37.2.12 with plain `adb`, ~40 MB a killed app (`pm clear`, `am
  force-stop`; an app brought back without a kill: nothing), in the emulator's graphics
  regions (`vmmap --summary <qemu pid>`: `IOAccelerator (graphics)`, `owned unmapped
  (graphics)` with `-gpu host`; `Malloc Large` with SwiftShader). A day of suites took it to
  an 11 GB footprint on a 16 GB Mac; macOS then compressed it, and the emulator froze for
  minutes (one tree read took 355 s, ANR dialogs, failed flows). 37.2.13 frees them (30 kills:
  graphics 115 → 156 MB). `device_prepare` reads the version from `ro.boot.serialno`
  (`EMULATOR37X2X12X0`) and warns below 37.2.13. Measure the emulator with `vmmap`'s
  physical footprint: `ps`'s RSS counts its shared memory twice.
- Android, an app that doesn't answer: each accessibility call into a window whose UI thread
  is blocked (an app hanging, an emulator the Mac starved of memory) waits 5 s and returns
  nothing. The agent's walks stop at the first such call (`child`, `STALLED_CALL_MS`), and
  SCREEN ends with a byte saying the read has that window in part; the host reads again until
  the app answers (`STALLED_READ_MAX_MS`, 60 s, then it goes on with the part read). Before,
  a walk went on, 5 s a node, and kept what it got: a read during an emulator stall took 355 s
  and lacked a third of the screen, and during a 15 s freeze of a test app (`kill -STOP`
  through `run-as`) a read without the app's window let `extendedWaitUntil: notVisible` pass
  on a button still on screen.
- Android's "… isn't responding" and "… keeps stopping" dialogs are answered on reads
  (`answer_error_dialog`; their buttons' ids, `android:id/aerr_wait` and
  `android:id/aerr_close`, are the same in every language), and the wait for a launched app
  reads the screen every 2 s. The app launchApp launched gets Wait; another app (its name,
  `op_label`, not in the dialog's title) gets Close app: Wait left CI's stalled launcher
  stalled, its dialog came back every ~5 s, and one that came up as the journey typed took
  the keys (the phone field stayed empty). The dialog is modal: it hides the windows under
  it from the accessibility window list, so the launched app never seemed to come to the
  foreground. `hide_error_dialogs` takes effect at once (API 37: `am crash` on Settings
  showed no dialog with it on, one with it off) but leaves a dialog already up, and Back
  does not close one: the workflow also ends the home app.
- iOS reads React Native's checkbox and radio state from the value it spells them into
  ("checkbox, checked"), and a text field's focus from XCTest's keyboard focus
  (`hasKeyboardFocus`; `hasFocus` is the focus engine's).
- The iOS agent sends frames as whole points clamped while still floating point (`px` in
  Screen.swift): XCTest reports some finite frames beyond `Int`'s range (FlashList 2.x's
  sticky-header container sits at about -1e19 while no header is pushed), and `Int(_:)` traps
  on them before `Int32(clamping:)` can clamp: the agent crashed on every read of that
  screen, and again after each restart (issue #30).
- The iOS agent passes the `NSError **` argument of XCTest's private selectors
  (`hitTestElement:withPoint:error:`, `attributesForElement:attributes:error:`,
  `_setAXTimeout:error:`) as an `AutoreleasingUnsafeMutablePointer`. The error written there
  is autoreleased; through an `UnsafeMutablePointer`, Swift released it once more, and the
  agent crashed in `objc_release` when the run loop drained its pool after a hit test that
  failed: a tap on an element whose center is off the screen, or the empty-read diagnostics
  over content XCTest cannot resolve (issue #37).
- Android `hideKeyboard` presses BACK only while a keyboard is up (a window holding
  `android:id/inputArea`, whatever the keyboard app): with a field focused and no keyboard
  yet, it waits for one up to 1.5 s (Speedrun Bench's inputs flow on an emulator loaded with
  busy loops: BACK went before Gboard had come, and took the app back to the Lab), and with
  none it does nothing (BACK would leave the screen). A keyboard that goes after the
  settle following BACK is settled again (`no_change_ms` 300): until React Native hears
  `keyboardDidHide`, a `ScrollView` with the default `keyboardShouldPersistTaps` takes the
  next tap to dismiss the keyboard (issue #26; Speedrun Bench's Keyboard taps screen, not
  reproduced locally).
- iOS `hideKeyboard` fails when the keyboard stays up, as Maestro's does ("Couldn't hide the
  keyboard"); the keyboard is found by its element (the number pad's delete key has another
  id). One that moves after a swipe is read again until it stops (the settle after a swipe
  leaves animations out: a keyboard going away read as up, without its keys). In a Flutter
  app (its bundle holds `Frameworks/Flutter.framework`, asked of `simctl get_app_container`
  once per app and run) it presses the keyboard's Done key (id `Done`) instead of swiping:
  Flutter dismisses the keyboard on no drag, and the 12-point swipe, under Flutter's 18-point
  touch slop, was a tap at the screen's center that focused the field there.
- iOS, Flutter: a node with children is a container holding the node itself, then its
  children, so a list is an empty `ScrollView` with its rows as its siblings. The host gives
  such a scroll view (its container's first child) the siblings after it when each lies in
  its frame (adopt_list_content): every check that looks for the list a row is in (where to
  drag, clipping, whether a drag moved the list) found none, and scrollUntilVisible waited out
  each drag (a list without text reads as re-rendering). A row's text is its label there, and
  the scroll signature counts labels. Flutter cuts a row's frame to the list's edge itself,
  so a row partly scrolled away reads as fully shown.
- iOS drags (scrollUntilVisible) end at 80 points/s: Flutter flings from 100
  (BouncingScrollPhysics), and at 200 its lists glided for ~1 s past the settle, a tap in the
  glide only stopping the list. A rest before the lift did not stop it.
- scrollUntilVisible's vertical drags start in the list nearest the screen's center when no
  list holds the center (a modal bottom sheet at half height: the center was its top edge,
  Flutter Bench's sheet did not scroll); on Android a tenth of the way in from its edge, as
  long a drag as one from the center.
- A tap that is the first touch in a window that had just come (no touch or key went to it
  before: the agent keeps the windows input went to), and changed nothing in it, is tapped
  again 300 ms later, twice at most (not with `retryTapIfNoChange: false`). A window back from
  under another is none that came: the app's window leaves the window list while a React
  Native modal shows, and from v0.4.10 to v0.4.12 its first tap after the modal closed, on
  Speedrun Bench's second order popup (a press that acts 2 s later with nothing drawn), was
  tapped again and pressed it twice (Popups ~1.2 s longer; Compose Bench's Send checks it). A
  team's tap on the notification permission dialog's Allow, ~150 ms after the dialog came,
  did nothing on both attempts. Nothing changed: no view reported a click (the agent's
  settle tells of a `TYPE_VIEW_CLICKED` after the action), the window drew no frame, the
  element's window says the same (`window_content`: classes, texts, ids, states, not
  positions), and no window came. v0.4.10 required the whole screen unchanged and a settle
  that saw nothing, and never tapped again on the team's CI: as the dialog's transition
  ended, the app's window under it left the list, and that ended the settle; in Compose
  Bench, the status bar's signal went from three bars to full. Compose Bench's Consent
  dialog ignores its first touch in its first second (it took no touch in its first 400 ms
  before, which a slow tap missed); Notifications asks for Android's own dialog. A tap on a text field that
  left the focus where it was is tapped again when the screen is as it was, the keyboard's
  window left out of that comparison (`app_hash`): with a software GPU the keyboard redrew
  after the tap, and the text went into the field before.
- A spinner in a list is no loading overlay (`loading_cover`): a scrollable node between the
  candidate and the spinner (the candidate included) makes it a row's. Compose reports a node
  at the bounding box of its part left uncovered: a list under inset tabs, at its whole
  frame, held the tabs' centers, and its running-task rows' spinners made it an overlay; a
  tap on a tab waited ~17 s (Compose Bench's Tasks). A list whose rows all show is not
  scrollable (Medium_Phone's taller screen fits the 12 rows: 17 s again, v0.4.10 and v0.4.11
  alike), so a node the element is drawn over (`drawn_over`: the tabs' branch has the higher
  drawing order where the two part) is no overlay either; an overlay is drawn over what it
  covers. SPEEDRUN_DEBUG names the overlay.
- Android touches (`TAP`, `PRESS`, `SWIPE`), keys, typing and erasing in another window than
  the last input's wait for window transitions first (keys since v0.4.9: a key goes to the
  focused window, which a closing one can still be; issue #9's reporter saw a second back
  after one that closed a sheet's editor leave the sheet open, on v0.4.8, not reproduced
  here): a window that is opening takes no touches until its transition
  ends, and the one under it none either (`InputDispatcher: No new touched window at (x, y)`).
  Async, that injection went fine and the tap was reported done, the app never seeing it
  (issue #9: an Activity's Button tapped ~230 ms into its open transition, API 35 on CI;
  here with the transition scale at 5). The wait is `UiAutomation.syncInputTransactions(true)`
  (hidden): the window manager waits until no transition or window animation runs (up to
  5 s), then for the dispatcher to have the windows. UiAutomation's injection, which
  UiAutomator and so Maestro use, does it before every DOWN and UP; it costs ~30 ms with
  nothing running, hence only on a new window. Then the DOWN goes in wait-for-result mode,
  and one the system dropped (`Dropping event because there is no touchable window`) goes
  down again every 30 ms for up to 2 s. That alone does not catch it with gesture
  navigation: a system spy window under every touch takes the DOWN, which counts as
  delivered. The response carries the wait and the drops; the host notes them, and fails the
  command when every DOWN was dropped.
- Android `SWIPE` waits when its back-dated down time would come before the last event
  injected: Android 17's input verifier drops a gesture whose down time goes backwards
  ("Down time went backwards"), and one that starts, in event time, before the previous one
  lifted came out reversed (touch resampling mixed the two: a swipe up after a swipe right
  read as down).
- On iOS a quiescence wait is cut at 2 s (XCTest's application-state timeout, set through
  `_XCTSetApplicationStateTimeout`, as WebDriverAgent does), then the settle waits for the
  event loop only and compares signatures: under an open context menu animations never
  finish, and XCTest waited 60 s after every long press that opened one.
- Found by the benchmark app (bench/app), fixed:
  - `runFlow: file:` with an absolute path is taken as is (Maestro's Path.resolve); it was
    joined onto the flow's folder.
  - A selector without text, id or size whose first filter is relative (`below`, `above`,
    `leftOf`, `rightOf`) orders its matches by distance, centers to the nearest anchor, then
    keeps the deepest (Maestro's relativeTo sorts by distance and its intersect keeps the
    first filter's order; with a text filter first, document order stays).
  - A tap whose element moved is repeated only if every text of its window is still there: a
    keypad's fourth digit replaced the title and showed an error above the keys, which moved
    them, and the repeated tap typed a fifth digit.
  - iOS typing: when the focus moves to another field after the first character (a code
    split into one box per digit), the rest goes one key at a time, each once the focus
    moved on (at most 400 ms): keys sent while the focus moves are lost.
  - A second `takeScreenshot` into the same folder failed: Odin's make_directory_all
    reports `.Exist` for a folder already there (make_dirs).
  - iOS's scroll indicators ("Horizontal scroll bar, 1 page", value "0%", a 30-point touch
    area over the list's bottom) no longer count as covers in `scrollUntilVisible`.
  - `scrollUntilVisible` measures an element's visible part against its whole frame where a
    scroll view cut it (iOS clipping kept only the visible part, so a row half under the
    list's edge counted as fully visible). It stopped with a row's visible part centered 5
    points above the screen's bottom, in the home indicator's strip, where iOS took the tap
    and then lost the next one.
  - A `when: visible` whose element shows up while it waits settles before it says yes, as
    find_element does: the tap that follows landed while a React Native modal was still
    presenting, and UIKit dropped it.
  - iOS SCREEN ends with a byte: 1 when the app's part differs from the signature the last
    SETTLE ended on (Screen.settledSignature). find_element and `when: visible`, finding
    their element on such a read, settle first: a popup that came up just after the last
    settle (a badge 0.8 s after a rating prompt closed) is still sliding in and takes no tap.
    Nothing changes between commands on most screens, so it costs nothing there (Settings
    13.6 s, as before).
  - `scrollUntilVisible` that drags an element already on screen (centering it, clearing a
    cover) waits for the drag to show before it ends, as it does before the next drag:
    Android's SWIPE is injected at once and played out by the app after, so the next read
    could still be the screen before the drag, and the tap that followed landed on a list
    starting to move, which React Native takes as a touch to stop it (1 run in 6 failed).
- iOS screens with an endless animation: an element moving on every read (an Animated or
  Reanimated loop updates the model layer every frame, so its accessibility frame changes)
  kept signatures from ever agreeing, and each settle ran to its 10 s timeout. Screen tracks
  each node by identity (depth, type, flags, texts, id; the n-th alike told apart by order)
  and when it began moving on every read; one moving for 500 ms while at most a third of
  the nodes move is restless: its frame is left out of the signature and its node carries
  flag 128 (`Restless`), which the host's hash skips too. A scroll or a JS-driven
  transition moves most nodes and is still waited for. Core Animation loops (spinners,
  Lottie) never counted: the model layer does not move and XCTest's quiescence ignores
  repeating animations. Measured on a test app: 14.3 s to 6.1 s for 10 commands, the
  same as with no animation. A pause of up to 600 ms (`restlessPauseNs`) does not end a
  node's moving: a shimmer's highlight, clipped by its block, holds still while it is out
  of it, and with one of Speedrun Bench's three skeleton highlights paused for a read the
  settle after "Continue as guest" waited for the feed and its promo (2.3–3.9 s) instead
  of 1.1 s, in 4 runs of 6 (found through sessions: `speedrun do` per step).
- Android screens with an endless animation: an Animated loop (native or JS driver) or a
  counter draws a frame every ~18 ms forever, and the settle needs 34 ms with none. It ended
  only when a read fell in the loop's turnaround, at random (1-7 s), else at its 10 s
  timeout: the animations flow took 81-148 s, three of its scenes timing out on most taps.
  Now, once changes have gone on for 500 ms, the agent also reads the active window's tree
  every 100 ms (`Restless` in Agent.kt), with the iOS rules: a node whose frame or text
  changed on every read for 500 ms, at most a third of them changing, is left out of the
  signature (a pause under 600 ms does not end its moving), and three reads that agree, the
  main thread idle, settle the screen (method 3, "an endless animation left out" in
  SPEEDRUN_DEBUG). Nodes are told apart by kind, id and depth (and order), not their text,
  so a counter stays one node. Each of those taps 1.4 s; the flow 35 s; the other scenes,
  and screens whose changes end within 500 ms, settle as before.
- React Native apps: settle also waits for the app's JavaScript thread to go idle (busy =
  it ran more than 40% of the last 40 ms), 2 s at most (an app whose JavaScript stays that
  busy is not waited for again until it has been seen idle). The tree shows the next screen
  as soon as JavaScript commits it, but React Navigation's JavaScript stack before version 7
  keeps the closing card mounted and touchable (Android: a view at opacity 0 takes touches)
  until its animation's end reaches JavaScript, and the screen under it ignores touches
  until then: with JavaScript busy (a debug bundle on a CI runner), the next tap landed on
  the invisible card's row (Android) or nowhere (iOS), and `inputText` typed into nothing.
  The bench app's Transitions screen and `transitions.yaml` reproduce it (800 ms of
  JavaScript after the choice). Android reads the thread's `schedstat` in `/proc` (thread
  `mqt_js`, `mqt_v_js` with the new architecture; only the shell agent can see the app's
  process), iOS libproc's thread info (`com.facebook.react.JavaScript`, or
  `.runtime.JavaScript`; a simulator's apps are processes of the Mac): `JsThread.kt`, and
  `JsThread` in `Settle.swift`. Other apps have no such thread and settle as before. All
  the process's JavaScript threads are followed, their CPU time added up (an Expo dev client
  runs two runtimes, its launcher's and the app's), and SPEEDRUN_DEBUG's settle notes say how
  much JavaScript ran meanwhile (`JavaScript ran N ms`, the settle response's `js_ran_us`).
  JavaScript can still pause between the steps of a navigation, and a settle end in such a
  pause (issue #20: 212 ms after the tap, JavaScript idle, then busy for a second), so on
  Android two more checks follow it:
  - Another screen over the element (`screen_over`): what covers its center sits in a
    screen-sized container that is not one of the element's, with the bounds of the element's
    own, and drawn over it. The tree keeps the closing screen (the agent reports views hidden
    from accessibility), but its order says nothing about what is on top: Android lists
    siblings by place, and the closing list came *before* the form. Each node carries its
    drawing order among its siblings (`AccessibilityNodeInfo.getDrawingOrder`, the node
    format's last field, 0 on iOS and the web): where the two containers' branches part, the
    higher one is drawn over. The tap waits for that screen to go (`SCREEN_OVER_WAIT_MS`),
    settles, finds the element again. Bench: Transitions' second pick, which starts closing
    the list after 150 ms of idle JavaScript.
  - A slow first read after a settle (over 150 ms and 4x the median of the reads before it,
    in an app whose JavaScript threads ran): the main thread was at work again, so settle
    again and read again, once. Issues #19 and #20 had 418-821 ms reads where they took ~45;
    the bench suite hits it ~8 times (a keyboard still closing, a dialog going), ~100 ms each.
- Taps and drags are a finger on the touchscreen: each MotionEvent gets a pointer of tool
  type `TOOL_TYPE_FINGER` and the touchscreen's device id, as `adb shell input` and UiAutomator
  send them. `MotionEvent.obtain(down, time, action, x, y, meta)` leaves the tool type unknown
  (and the device 0), which Compose turns into `PointerType.Unknown`: an app's Compose text
  fields never took the focus from such taps, while its buttons did (issue #8; not reproduced
  in the bench's native lab, even with that app's Compose BOM 2026.05.01 and Material 3
  1.5.0-alpha18, which the lab now uses, its first field focused on entry).
- A tap on a text field, or on an element holding exactly one (a test tag on a wrapper, as in
  issue #8), is checked for the focus: when the field is still unfocused and the screen
  exactly as it was (`hash` unchanged), the tap was lost (another field kept the focus, and
  `inputText` typed there), and it is tapped again at the same point, once. Android asks the
  agent's `FOCUS` op where the input focus is (~2 ms, after every such tap) and reads the
  screen only when it is not where the field was; iOS reads only after a tap whose settle saw
  no change. No retap after any change: a field that opens a picker takes no focus. Android's
  "the tap changed nothing yet" wait leaves such taps out. `TYPE` reports whether a field had
  the input focus (Android: `findFocus(FOCUS_INPUT)`, else a focused editable node in the
  active window; iOS: an element with keyboard focus, else the keyboard up, as a React Native
  field grouped with its label reports none); without one, the step ends WARNED (the
  runner's `warning`). Bench: Transitions' reference field, under a see-through layer that
  takes the first touch only; the native lab form's code field, its test tag on a box.
- `SPEEDRUN_CONDITION_TIMEOUT_MS` replaces the 7 s of a `when:` check (not of an
  assertion or a lookup): flows that dismiss popups "if they show" after every action
  otherwise wait 7 s after each. A condition's own `timeout` (a field Maestro does not
  have, so such a flow no longer runs there) overrides it for one check.
- `scrollUntilVisible` drags without a fling on both platforms, so the content stops as
  the touch ends (Android: 50 ms, still for 60 ms, then a CANCEL up or down, a lift
  sideways; iOS: see above). It reads the
  screen right after each drag and drags again as soon as the element is not on screen,
  the last drag shown; it settles only once the element shows, for the checks on visibility
  and centering on a still screen, as Maestro's. Maestro looks for the element for 500 ms
  before every swipe, then settles after it, a fling included. A drag moves the content by
  about its length (40% of the screen, 80% sideways, less the touch slop), less than a
  fling, so long lists take more of them, and `speed` changes nothing. In Android Settings
  this took a scroll from 0.8 s to 0.33 s.
- Android `setLocation`/`travel` set the providers from the agent (one binder call each);
  `cmd location` is the fallback when the agent runs as the instrumentation.
- Regexes use Odin's engine: Java-only syntax (lookaround, inline flags, atomic groups,
  `\p{...}`, possessive quantifiers) is rejected; patterns invalid in both match as plain
  text, like Maestro's fallback (`SPEEDRUN_DEBUG` says so). Groups are made non-capturing
  before compiling (the engine allows 10 capturing groups; Java has no limit). A program
  holds at most 32767 instructions and 255 character classes: past that, a pattern is
  compiled in parts, halves of its top-level alternatives, and matches when one part does
  (issue #5: 120 generated alternatives); a part with no `|` left that is still too big is
  an error naming the pattern, never text. Odin's matcher sizes its state to the program on
  every match (~0.04 ms for a full one), so an empty value (most hints and descriptions)
  uses the result computed at compile.
- When a selector matches in several windows, the active window's elements come first.
  Maestro gathers windows in a hash set, so its order there is arbitrary. Toasts are not in
  the hierarchy.

## Known limits (deliberate for now)

- **Settle cannot see frames on Android 12+.** `getWindowContentFrameStats()` reads the
  window's own layer, but windows draw into a child (BLAST) layer, so it reports no frames.
  Settle relies on window switches and an idle probe for screen transitions, and on
  accessibility events for in-place changes (scroll, typing). Apps send those at most every
  ~100 ms, so an in-place change costs a 120 ms quiet window. Ways under it: per-layer frames
  from SurfaceFlinger (`--frametimeline` has them, but a dump takes ~12 ms), or an in-app
  debug library that hooks `Choreographer` (the Espresso/Detox approach).
- **`SWIPE` timestamps are synthetic for drags:** scrollUntilVisible's drag is injected at
  once with the timing of a real drag, so the app sees the right speed without the tool
  waiting it out. Only the first two MOVEs wait about one frame each for the app (a scroll
  container must intercept one of them before the rest, which come as one batched MOVE: an
  intercepting parent spends that MOVE on intercepting, so nothing would scroll), and the lift
  ~25 ms after the moves, a frame later. Two, because the view under the finger may keep its
  parent from intercepting until the first MOVE: React Native's TextInput does on DOWN, and
  gives the gesture back on its first MOVE when it cannot scroll itself. With one, a drag that
  started on a form's field did not scroll (issue #6: on a CI emulator, unless the batch
  happened to span two frames). The flow's `swipe` and `scroll` (the fling flag) play out in
  real time instead, as a finger's: sent at once, a React Native Gesture Handler pan sometimes
  ended with no movement (1 run in 3 of the benchmark app's gestures flow). They play out as
  `adb shell input swipe` does: each MOVE once the app has handled the one before (injected
  waiting for it to finish), where the finger is at the time it carries, the last with the
  lift. A slow app then takes one MOVE a frame. At 120 Hz regardless, a software-rendered
  emulator (400 ms a frame) got dozens a frame, and Compose's `draggable`
  (`AnchoredDraggable`, `SwipeToDismissBox`; Compose 1.12 keeps its fix behind
  `isDraggableVelocityTrackerFixEnabled`, off) measures the finger from the element it drags,
  which moves once a frame: the positions jump back at each frame, and a lift within 100 ms of
  one read the velocity backward, past the 125 dp/s that sends the element back (~1 swipe in 3
  at 400 ms frames: Compose Bench's Player). An agent that fell behind and sent the steps it
  missed stamped late but placed on schedule made the same jumps. The response reports the
  moves, the longest gap between two events and the gesture's length (`the swipe played out
  in`, in the trace). Flows fling like `adb shell input swipe`, as Maestro does; without the
  fling flag the pointer stops before lifting and the content moves by the drag distance: a
  still MOVE more than VelocityTracker's 40 ms "pointer stopped" threshold after the last
  moving one clears the velocity. Lifting late is not enough for `ScrollView` (React Native's
  lists), which reads the velocity before adding the UP to its tracker; `RecyclerView` adds it
  first. That kept a fast emulator from flinging, not CI's starved one: with the cancel flag
  (the host sets it for up and down drags) the gesture ends with a CANCEL instead, and scroll
  views fling only on an UP (`ScrollView` and `RecyclerView` end a cancelled drag where it is,
  Compose and Flutter with no velocity). A cancelled drag skips what a lift does after it: a
  paging list does not snap (an old `ViewPager` snaps back), and React Native sends no
  `onScrollEndDrag`.
- **`TYPE` uses the virtual keyboard key map**, like `adb shell input text`. Text with a
  character no key produces (most non-ASCII, emoji) goes in whole through accessibility
  instead: it replaces the focused field's selection and the cursor moves after it, as the
  IME Maestro switches to for such text commits it, without switching IMEs. With no focused
  editable field the command fails. Key events go through the IME before the field, about
  60 ms per key on the emulator. The last
  key of `TYPE` and `ERASE` waits until the app has handled it: the IME applies DELs
  asynchronously, and spare DELs once deleted the first characters typed next.
- **Keys go in chunks, stamped as they are sent:** the input dispatcher hands an app one key
  at a time, once it has handled the one before, and drops a key event 10 s past its event
  time as stale (`Dropped event because it is stale` in logcat). A text mapped to key
  events at once, stamped then and sent in one burst, lost its end with no error whenever
  the app took longer than 10 s to handle it all (issue #7: a starved CI emulator, an app
  just installed; reproduced on API 36 with a field that takes 150 ms a key: 29 of 52
  characters arrived; API 37 kept them all). Each chunk is sized to take ~500 ms at the
  pace of the one before, 4 keys at most (the first is two keys), and its last key waits
  for the app: to lose a key, the app would have to slow down past 2.5 s a key within a
  chunk. With 16 at most, Compose Bench's Notes on a dot whose frames took 800 ms went from
  ~30 ms to ~850 ms a key mid-chunk, and "Dark" came out as "Dk" (2 runs of 3). Waiting for
  every key works too but costs ~12 ms a key (52 characters: 1.5 s instead of 0.9 s); the
  chunks cost about 12 ms each.
- The settle after an action times out 10 s after the action's input ended, not after it
  began: typing 740 characters took 140 s on a team's emulator, and the settle after it ended
  at once ("Timeout: ui done 140472 ms").
- **Typing is checked, and what the field missed put in** (Android 14 and later, the key
  service up): before the keys, the agent reads the field's text and selection through the
  key service's input connection (provider `text`: `getSurroundingText`, the whole text, the
  app answering on its main thread; Compose answers with an offset of -1). After them, it
  waits for the field to hold the text typed in place of the selection, or, while characters
  are missing, for 800 ms with no change in it and no input started on it (4 s at most). When
  it holds that text with characters missing from the typed part only and the cursor after it,
  the typed part is replaced with the text through the connection (provider `replace`:
  `setSelection`, `commitText`), twice at most, while it helps (`checkTyped`). Letters are
  compared without their case: Compose Bench's upper-case Handle field starts input again on
  every key, and on Medium_Phone (API 37, Gboard 18.5) it lost 1 to 4 of 18 characters on
  every run, keys paced or not ("speedrun runs fast" as "SPEEDRU RUNSFAT"; v0.4.11 too); what
  is put in goes through the app's upper-casing too (6 runs in 6, ~1.1 s for the field). A
  field the key service cannot read (no connection while its input starts again: 2 runs in 4
  there) is read again for 200 ms. Anything else is left as it is: a field whose app changes
  what is typed otherwise (a mask), the focus gone to another field (a code's next box),
  Enter or Tab in the text. A length limit reads as
  characters missing at the end: put in once, refused again, and left. Every check is noted
  (`SPEEDRUN_DEBUG`: "typing checked: the field holds the text typed", "the field missed N
  characters: put in through its connection, ...", or why it was not checked).
  On a team's CI (API 35 x86_64, software GPU) the keyboard app lost characters paced or not,
  never the first, never one of a pair, most as it started again in the middle of the typing:
  their Compose app showed the keyboard again (`show(ime())`, `SHOW_SOFT_INPUT_BY_INSETS_API`),
  Gboard finished and started input again and built its keyboard anew, and dropped the key it
  got meanwhile ("Skip consuming an event as keyboard status is 0", ~40 ms before
  "onKeyboardReady"). Input started again on another node in the same place: v0.4.11 took it
  for another field (the node's identity) and left it. A field of the same kind, as wide, whose
  rows overlap (it grows as its text wraps), is now the same (`TypedField`).
  v0.4.11 typed what was missing again with keys, after erasing through the connection: on
  their CI runners it left letters out of place in the fields. That was taken for Gboard
  putting back a word it was composing (edits through the connection go behind its back), so
  the key service commits the keyboard app's word in progress as it is before its own edits,
  Backspace included: the connection (`AccessibilityInputConnection`) has no
  `finishComposingText` or batch edits; the service keeps the composing region the system tells
  it of (`onUpdateSelection`'s candidates), and `commitText` replaces the composing text. It
  was not that (v0.4.14): the letters out of place were the end of the field's old text, left
  by an erase. The tap on the field had put the cursor inside its text, `eraseText` deleted
  only what was before it, and the text typed next went in front of the
  rest; when the field's input started again mid-typing, the cursor went to the text's end and
  a key was lost, so the rest of the text came after the old text's end. `eraseText` now
  erases all of a field that holds no more than it erases (below). Compose Bench's Notes field
  misses its 10th edit once.
- **`eraseText` erases all of a field that holds no more characters than it erases**,
  wherever the cursor is: the cursor goes to the text's end first (the key service's
  `setSelection` on the connection, after committing the keyboard app's word; without the
  service, Ctrl+End and End before the DELs: an EditText goes to its text's end with the first,
  End alone only to the line's, and Compose maps no Ctrl+End but goes to the line's end with
  End). A tap puts the cursor where it lands, and at the center of a field whose text is longer
  than half of it that is inside the text: on Compose Bench, "abcdefghijklmnopqrstuvwxyz" tapped
  at the center, erased by 40, then "new@example.com" typed read "new@example.compqrstuvwxyz".
  A field holding more is erased from the cursor, as before. Accessibility's set-selection was tried before the injected DELs: it returned once
  Compose had taken it, yet Compose's key handling went on from the old cursor until the next
  frame.
- **Backspace goes through the focused field's input connection** (`pressKey: Backspace`,
  `eraseText`; Android 13 and later), as a keyboard sends it. React Native's `onKeyPress`
  hears only the input connection: a DEL injected as a hardware key deleted, but fired
  nothing unless the keyboard app turned it into a call on the connection. Gboard 18 does
  (the API 37 Play image), Gboard 15 does not (the API 36.1 Google APIs image: bench/app's
  inputs flow failed at "Backspaces: 2", on every build and with `adb shell input keyevent`).
  UiAutomation gets no input connection: AccessibilityManagerService hands one only to bound
  services that ask for the input method APIs (`startInput` walks `mBoundServices`). So the
  agent's APK has one, `KeyService` (`flagInputMethodEditor`, no events; window content to
  find which field input started on, below).
  At start the host installs the APK (`cmd package install`, when the installed one differs
  from the pushed one) and adds the service to `enabled_accessibility_services`
  (`accessibility_enabled` 1); `device_stop` puts both back as it found them. Right after an
  install the system can drop it from that list (1 of 2 tries): until `dumpsys accessibility`
  shows it bound, it is put back (3 s at most). It can also skip one still listed ("disallowed
  by AppOps", logged as the package was not known there yet), and once in ~10 local runs after
  the agent was replaced the service stayed unbound for the whole run (not reproduced in 8
  tries since): every 0.5 s unbound, it is taken out of the list and put back. The provider's
  first call waits for the service up to 2 s (it binds a moment after the run starts), and the
  typing check notes which part failed: the service not up, no input connection to the field,
  or the field not answering the read. The host builds that script by concatenation:
  `fmt` reads the shell's braces (`${i#package:}` came out mangled, so every run reinstalled
  the APK and hit that race). The agent
  connects its UiAutomation with `FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES`, or the service
  would be unbound while it runs. It asks the service through its content provider
  (`KeyProvider`, `getContentProviderExternal` then `IContentProvider.call`, as `content call`
  does): SELinux denies the shell user `connectto` on an app's local socket, not a binder
  call. Each press is a DOWN and an UP through the connection, with the soft keyboard's
  flags, then `getSurroundingText`, which the app answers once it has handled them. The
  connection comes a moment after a field takes the focus: the service waits for it (1 s at
  most), and after 200 ms asks for the input method APIs again (the flag off, then on), which
  binds it to the input under way within ~10 ms (forced on every press: 3 of 3). Once, in a
  session started as the APK was being reinstalled, the service got no input at all. With no
  focused editable field, or no service (before Android 13, the install refused, the
  instrumentation agent), keys are injected as before. Checked on API 36.1 (Gboard 15) and
  API 37 (Gboard 18): React Native, Flutter and Compose fields; bench/app's 21 flows took the
  same time with the service on (402 s against 407 s, each flow within 2 s).
- Typed keys wait for the system to start input on the focused field (Android 14 and later).
  Keys reach the app through the keyboard app, which learns of a field when input starts on
  it: keys typed before met a keyboard that took the field as it was. On CI (API 35, Gboard
  14), `inputText: sneaker` 120 ms after the tap on an empty search field left "nseaker": the
  "s" went in, then the "n" landed at the cursor the keyboard was told of, 0. The system
  tells the key service of each input start along with the keyboard app (`onStartInput`);
  the service then finds the field with the input focus (window content, its node cache
  emptied first) and keeps its node's identity (window id, `hashCode`: the same from any
  client). TYPE gives the provider the focused field's identity, and the service holds the
  call until input has started on it (1 s at most, then the keys go anyway; SPEEDRUN_DEBUG
  notes either). A window that takes the focus with no field starts an empty editor
  (`TYPE_NULL`): no field. Android 13 cannot empty the service's node cache (whose input
  focus can be the field before), so it does not wait. Backspace through the service waits
  the same way: the connection it holds before is the field before's (and is fetched again
  before each press). On the emulator here input has started by the time keys go (a wait of
  0–7 ms right after a tap); not reproduced locally, CI's emulator being slower.
  One look-up per input start, and none while speedrun types: the service takes the field
  the agent is typing into (provider `input`, until `typed`). A field whose app changes what
  is typed (a length limit, upper case) restarts input on every key; v0.4.8 looked the field
  up at each start, again every 16 ms for 300 ms while it found the same one, and an app with
  a large tree then typed 55 characters in 40 s instead of 22 (Compose Bench's Form "Handle"
  field: 3.8–4.4 s against 3.0–3.5 s; now 2.8–3.3 s). Compose reports the focus a frame or
  more after it starts input, so the field found can be the one before: while the agent
  waits, input that started on another field after its last touch (`since`) is looked at
  again every 50 ms. Keeping the node cache while the service is up (Compose sending events
  then) was tried and reverted: the lab's Compose screen missed "Count: 3".
- `SPEEDRUN_PACED_TYPING=1` (opt-in, the user's choice): TYPE_PACED sends each key once the
  one before changed the field. The key service counts the field's changes the system tells
  it of (`onUpdateSelection`, and input starting again), as it tells the keyboard app; the
  agent waits for the next one after each key (`change`, 500 ms at most; after two keys that
  changed nothing, the rest go unpaced). On a team's CI (API 35 x86_64, software GPU, Gboard's
  suggestions on) inputText lost one character now and then, never the first ("calendar" as
  "calendr", then "calenda"; Gboard's suggestions after "Large text" were for "tx"). Not
  reproduced here, starved or with `-gpu swiftshader_indirect`. Costs about a frame a key
  (Compose tells the input methods of a change on its next frame): 55 characters in 4.5-4.7 s
  against 2.8-3.6 s. Maestro types a key every 75 ms (UiAutomator's `pressKeyCode`, DOWN
  and UP each waited for, its idle wait turned off). On the team's CI it cut the losses
  but did not end them: typing is now checked instead (above).
- A full `TREE` read right after a screen change costs 25–70 ms: about 40 round trips to
  the app's main thread, since prefetching (at most 50 nodes per request) never spans
  sibling list items. Steps avoid it with `FIND` (~4 ms host view). Batched prefetch,
  warming the cache during settle and parallel fetches were measured and did not pay off.
  Later reads of the same screen are served from the accessibility cache (~3 ms).
- Only one `UiAutomation` client can exist at a time (agent, instrumentation or
  `uiautomator`); speedrun stops both kinds of agent before the baseline and at exit, and at
  start-up stops a Maestro driver left running by an interrupted Maestro run. Any other client
  holding it is reported, and the run stops.
- The shell agent relies on hidden APIs (`UiAutomation(Looper, IUiAutomationConnection)`,
  `InputManagerGlobal.injectInputEvent`), checked on Android 17 / API 37. Each one that is
  missing is logged and falls back (InputManager → UiAutomation injection; no UiAutomation →
  instrumentation).
- **A loaded host stalls the emulator.** Every hierarchy read waits on the target app's main
  thread; with the Mac busy, reads and shell commands were seen to block for 2–9 s and one
  `assertVisible` right after `launchApp` timed out. Rerun on a quieter machine before
  trusting a failure or a number.
- Speedrun goes through the `adb` binary for `forward`/`push`/`install` (about 0.5 s of
  start-up per run). It could speak the adb wire protocol directly.
- Animations are disabled by every run and session (normal practice for UI tests;
  `--animations fast` sets 0.1, `normal` 1): `device_prepare` reads
  `window_animation_scale`, `transition_animation_scale` and `animator_duration_scale` in the
  same `adb shell` that sets them, and `device_stop` puts them back in the one that stops the
  agent (no extra round trip; nothing when they were as wanted already; `null`, never set,
  reads as 1). `session stop` waits for the session process to exit, so the device is back
  as it was when the command returns.
- The scales as found are kept on the device while the run lasts
  (`/data/local/tmp/speedrun-scales`: the scale the run set, then the three it found), not in
  the host's memory: a run that could not put them back (`kill -9`, a crash, a closed
  terminal) leaves the file, and the next run on that device keeps what it holds as the
  scales found, so they come back when that run ends (issue #33). The file is believed only
  while the three scales are still what its run set: changed since (by hand, by another
  tool), they are kept as they are now. Nothing puts them back between a killed run and the
  next one: that would take a process on the device that outlives the host's.
- `device_stop` also runs in the signal handler (Ctrl-C, SIGTERM), under
  `runtime.default_context()`: the heap allocator, where a run's is an arena
  (`run_test_cli`). It must free nothing the run allocated: freeing the run's copy of the
  scales there aborted speedrun (exit 134, depending on what the arena held before the
  string) before any `adb` command had run, so the scales stayed at 0, the agent up and the
  forward in place (issue #33).
- `--animations` (`Animations` in device.odin) is one setting for all three platforms, each
  with its default (`animations_for`): Android `off`, iOS `fast` (UIKit's
  `UIAnimationDragCoefficient` 0.1), the web `normal`. `off` adds iOS's Reduce Motion and,
  on the web, `prefers-reduced-motion` (`web_media`, sent with the color scheme: one
  `Emulation.setEmulatedMedia` sets both) and `Animation.setPlaybackRate` 100 (`fast`: 10).
- A Toast is a window of its own that `getWindows()` leaves out (it takes no touches). The
  agent keeps the texts of the last `TYPE_NOTIFICATION_STATE_CHANGED` event from
  `android.widget.Toast` for 3.5 s (`LENGTH_LONG`, as Maestro) and adds them to each read as
  roots of their own: an `android.widget.Toast` node per text (the message, and on recent
  Android versions the app's name), near the bottom of the screen.
