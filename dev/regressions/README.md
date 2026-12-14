# Regression checks

Checks for bugs that a flow alone can't show, or that need a device in a particular state.
The Journey workflow (`.github/workflows/journey.yml`) runs them on every push to main and on a
run started by hand. Run them from the repository's root.

| Check | Issue | Needs |
|---|---|---|
| `android-open-link.sh` | #29: `openLink` with a space, and with `am start` arguments after the link | an emulator with Speedrun Bench installed |
| `android-interrupt.sh` | #33: Ctrl-C and SIGTERM put the animation scales back and stop the agent; after `kill -9`, the next run puts them back | an emulator |
| `ios.sh` | #30: a frame beyond `Int`'s range; #31: `permissions: all: allow` grants Photos, Contacts and Calendar (Photos was not granted on iOS 26 and 27); #37: a hit test that fails does not crash the agent | Xcode and a booted simulator (`DEVICE=<udid>`) |
| `../flows/web/intl.yaml` | #32: `Intl.DateTimeFormat` and `toLocaleString` with a `timeZone` | any device; the web job runs it |

On Linux, Ctrl-C and SIGTERM put the scales back even before #33's fix: the crash needed
macOS's allocator and what the run's arena held. The `kill -9` checks fail before the fix on
any machine.
