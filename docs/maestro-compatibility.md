# Maestro compatibility

Speedrun reads Maestro 2.11 flow syntax and follows its behavior: how selectors match, which
element wins, timeouts, conditions, variables and scripts. Like Maestro, it is strict. An
unknown command or field is an error, and so is a Maestro feature speedrun does not support
yet. So a flow that loads runs as written; nothing is skipped silently.

In short: every Maestro command, selector, condition and script for Android, iOS and the web
is supported, except the AI commands (and `startRecording` on the web). The lists below are
complete.

## Supported

### Commands

`launchApp` (`clearState`, `clearKeychain`, `stopApp`, `permissions`,
`arguments`), `stopApp`, `killApp`, `clearState`, `setPermissions`, `tapOn`, `doubleTapOn`,
`longPressOn`, `assertVisible`, `assertNotVisible`, `assertTrue`, `extendedWaitUntil`,
`inputText`, `inputRandomText`/`Number`/`Email`/`PersonName`/`CityName`/`CountryName`/`ColorName`,
`eraseText`, `hideKeyboard`, `back`, `pressKey`, `scroll`, `scrollUntilVisible`, `swipe`,
`waitForAnimationToEnd`, `openLink`, `takeScreenshot`, `assertScreenshot`,
`startRecording`, `stopRecording`, `addMedia`, `setLocation`, `travel`, `setOrientation`,
`setDarkMode`, `toggleDarkMode`, `assertDarkMode`, `assertLightMode`, `setAirplaneMode`,
`toggleAirplaneMode`, `clearKeychain`, `copyTextFrom`, `setClipboard`, `pasteText`,
`runFlow`, `repeat`, `retry`, `evalScript`, `runScript`. Every command takes `label` and
`optional`.

### Selectors

`text`, `id`, `index`, `enabled`, `selected`, `checked`, `focused`,
`width`/`height`/`tolerance`, `below`, `above`, `leftOf`, `rightOf`, `containsChild`,
`containsDescendants`, `childOf`, `traits`, `css` (web), and on taps `point`, `repeat`, `delay`,
`retryTapIfNoChange`, `waitToSettleTimeoutMs`, `waitUntilVisible`.

### Flow config and conditions

Flow config: `appId`, `url` (a [web flow](web.md)), `name`, `env`, `tags`, `properties`,
`onFlowStart`, `onFlowComplete`.
Conditions (`runFlow`'s and `repeat`'s `when`/`while`): `visible`, `notVisible`, `platform`,
`true`.

### Workspaces

`config.yaml` with `flows` globs, `includeTags`/`excludeTags`,
`executionOrder` and `testOutputDir`.

### JavaScript

`${...}` expressions, `evalScript` and `runScript`, with `output`, `maestro`
(`platform`, `copiedText`), `json()`, `relativePoint()`, `console.log`, `http`
(get, post, put, delete, request) and `faker` (Datafaker's common providers).

Dates format as Maestro's GraalJS (ICU 76) formats them, character for character, with ICU's
own data: `Intl.DateTimeFormat` (`format`, `formatToParts`, `resolvedOptions`,
`supportedLocalesOf`) and `toLocaleString`, `toLocaleDateString` and `toLocaleTimeString`, with
every option, in the locales of 36 languages and every region ICU has for them (`fr-CA`,
`es-MX`, `zh-TW`...): English, French, German, Spanish, Italian, Portuguese, Dutch, Swedish,
Danish, Norwegian, Finnish, Polish, Czech, Slovak, Hungarian, Romanian, Greek, Turkish, Russian,
Ukrainian, Bulgarian, Croatian, Serbian, Slovenian, Estonian, Latvian, Lithuanian, Catalan,
Japanese, Chinese, Korean, Vietnamese, Indonesian, Malay, Hindi and Hebrew
(`toLocaleDateString('de-DE', { day: 'numeric', month: 'long' })` gives `3. Dezember`). A
locale ICU lacks falls back as in Maestro (`fr-US` formats as `fr`). A `timeZone` is named in
any case, and its rules come from the computer's time zone database (`/usr/share/zoneinfo`, or
`TZDIR`); without one, times are in the computer's time zone, as `getHours()` has them. Unlike
Maestro, the default locale is always `en-US` (Maestro's is the computer's), and
`supportedLocalesOf` lists only the locales speedrun formats. The rules of a zone are the
computer's database's, which may be newer than the ICU data inside Maestro. An error that says
so, never a date in another format or time zone: another language (such as Arabic, Persian or
Thai), calendar or numbering system, the generic time zone names (`shortGeneric`,
`longGeneric`), a long time zone name (`timeZoneName: 'long'`, `timeStyle: 'full'`) outside
English (UTC's work in every language), and a computer without a time zone database (it names
the `tzdata` package and `TZDIR`). The rest of `Intl` (`NumberFormat`, `Collator`...) is not
there.

## Not supported

- AI commands (`assertWithAI`, `assertNoDefectsWithAI`, `extractTextWithAI`) and `--analyze`.
- `startRecording` in web flows.
- Real iOS devices (iOS simulators are supported; real Android devices are too).
- `--api-url`, `--api-key` and `--reinstall-driver` are accepted and ignored.

## Differences you may notice

- **Steps run back to back.** Speedrun reads the screen in milliseconds, so lookups retry
  far more often within the same timeouts, and a step starts as soon as the app has settled.
- **In a React Native app, settled includes its JavaScript thread being idle** (2 s at most).
  A screen that is closing can still take taps after the screen under it shows (React
  Navigation's JavaScript stack before version 7), until JavaScript catches up; a tap during
  that time would reach the closing screen, or nothing. On Android, a tap on an element that
  such a screen still covers waits for it to go too (2 s at most).
- **A tap that missed a moving element is tapped again.** When the element moved between the
  lookup and the tap (a screen still laying out), nothing changed after the tap, and the
  element is still there, unchanged, on the same screen, Speedrun taps it again where it is
  now, once. `retryTapIfNoChange: false` on the command turns that off: exactly one tap.
- **A tap on a text field that did not give it the focus is tapped again.** When the screen is
  exactly as it was after the tap and the field (or the one inside the tapped element) still
  doesn't have the focus, the tap was lost: Speedrun taps once more, so `inputText` types
  into that field and not into the one that had the focus. `retryTapIfNoChange: false` turns
  that off too.
- **`inputText` when no text field has the focus ends as a warning** that says so, at that
  step: the text may have gone nowhere. The flow goes on.
- **Android animations are turned off** for every run and session, as is usual for UI tests,
  and put back as they were when it ends (after a run that was killed, when the next one
  ends).
- **iOS apps started by `launchApp` animate 10x faster.** This speeds up screen transitions
  without changing what the flow sees. A flow can pass the launch argument
  `UIAnimationDragCoefficient: 1` to keep normal speed.
- **`--animations off|fast|normal|default`** changes both, on every platform: `normal` runs
  everything at 1x, and `off` also turns the iOS simulator's Reduce Motion on for the run
  (React Native's animations end at once) and back as it was afterwards
  ([details](cli.md#speedruns-own-options)).
- **iOS `clearState` empties the app's folders instead of reinstalling it**: ~0.7 s faster,
  and the app starts faster after it. It resets what reinstalling does: the app's files and
  settings, its app groups' and extensions', its permissions and location access. What a
  reinstall keeps stays: the keychain, and an app group another installed app shares. The
  notification permission stays when it is already what the launch asks for (Maestro sets it
  before launching, so no alert shows either); otherwise, or when the app has notifications
  scheduled or in Notification Center, the app is reinstalled. Items the app added to
  Spotlight or Siri suggestions stay, and its home screen icon stays where it was.
  `SPEEDRUN_CLEAR_STATE_REINSTALL=1` always reinstalls it.
- **`scrollUntilVisible` scrolls without momentum**, so the list stops where the finger
  stops, even on a slow CI emulator. It takes more, shorter swipes, and its `speed` has no
  effect. `swipe` and `scroll`
  fling as in Maestro.
- **`scrollUntilVisible` drags in the list when the screen's center holds none**, such as a
  bottom sheet that covers the lower half of the screen: it starts in the list nearest the
  center. Maestro drags from the center, on the sheet's edge or the dimmed screen behind it,
  and the list does not move.
- **`scrollUntilVisible` scrolls the element clear of what is drawn over it** (a sticky
  footer, a floating search bar), so a tap that follows lands on it. Maestro stops once the
  element is on screen, under the footer or not.
- **A tap on an element something fixed covers** (a sticky footer or header, the keyboard)
  **scrolls it clear first**, as a user would, when it is in a list; otherwise it lands on
  the part of the element that shows. Maestro taps the element's center, which hits what is
  on top: on a small screen, a footer's button instead of the element under it.
- **On Android, a tap on an element the keyboard hides entirely hides the keyboard first**
  (as `hideKeyboard` does), then taps the element where it is: a dialog's button under the
  keyboard that the dialog's field brought up. Maestro taps the keyboard there. A tap whose
  element the keyboard has come over since the screen was read is not made, and the element
  is found again.
- **Android `hideKeyboard` with no keyboard up does nothing.** Maestro presses Back anyway,
  which takes the app back a screen. A keyboard still coming up for a field that has the
  focus is waited for, up to 1.5 s, then put away. Once it has gone, Speedrun waits for the
  app to take that in: until React Native has heard the keyboard go, a `ScrollView` takes the
  next tap as the one that dismisses the keyboard, and the tap does nothing else.
- **`eraseText` erases all of a field that holds no more characters than it erases**,
  wherever the cursor is. A tap puts the cursor where it lands, often inside the text, and
  Maestro erases only what is before the cursor: the rest stays, and the text typed next
  goes in front of it. A field holding more is erased from the cursor, as in Maestro.
- **`longPressOn` holds for 1.2 s**, where Maestro holds 3 s: past the 0.4–0.8 s after which
  apps take a touch as a long press (on Android, at least the device's touch & hold delay
  plus 0.7 s). For an app that waits longer, set `SPEEDRUN_LONG_PRESS_MS`.
- **iOS `doubleTapOn` lands as a double tap in React Native apps**: its two taps are one
  gesture, 200 ms apart (Maestro's arrive too far apart for a 300 ms double-tap window).
- **Several devices connected and no `--device`:** Maestro asks which one to use. Speedrun
  takes the first Android device, else the booted simulator.
- **Regular expressions:** Speedrun's engine reads classes, `\d` `\s` `\w` (ASCII only),
  `.`, repetitions (greedy and lazy), groups, `|`, `^` `$` and `\b`, plus Java's `\uHHHH`,
  `\xHH` and `\x{H...}` and the inline flags `(?i)`, `(?s)` and `(?u)`. Matching always
  ignores case, and `.` also matches a line break. Other Java-only syntax (lookarounds,
  `(?m)`, `(?x)`, atomic groups, possessive repetitions, `\p{...}`, `\Q...\E`) is rejected
  with an error that names it. A pattern that is invalid in both tools matches as plain
  text, as in Maestro. The engine has size limits: a pattern is split at its top-level `|`
  when it is too big (a list of thousands of alternatives works), and a part without one
  that compiles to more than 32,767 instructions or uses more than 255 character classes
  is an error.
- **iOS `hideKeyboard` in a Flutter app presses the keyboard's Done key** instead of
  swiping: Flutter closes the keyboard on no swipe, and the second of Maestro's swipes is
  short enough to be a tap at the screen's center there, which can land on another field or
  a button. A field without a Done key (multiline, a number pad) keeps the keyboard up, and
  the command fails, as in Maestro.
- **iOS: what a list has scrolled out of view is not visible**, as on Android: an element's
  bounds are cut to the scrolling area around it, and taps aim at the part that shows.
  Maestro counts an element as visible when its frame is on screen, even if the list hides it.
- **Not in the screen hierarchy:** Android toasts, and iOS Safari web views.
- **A tap waits for a disabled element to turn on** (a button enabled once a form is filled
  or a request ends), up to 3 s, then taps anyway. Maestro taps it at once, and the tap
  does nothing. A selector that names the state (`enabled: false`) taps at once.
- **A tap waits while a loading overlay covers its target**: a layer drawn over the screen
  with a spinner, often see-through, that takes the touches while the app loads. Speedrun
  does not wait for spinners elsewhere (they may never stop), but it does not tap through
  one.
- **iOS screens with an endless animation settle anyway.** An element that moves on every
  read (a looping animation, a marquee) while the rest of the screen holds still is left
  out of the wait.
- **Android's "… isn't responding" and "… keeps stopping" dialogs are answered**: Wait
  when the dialog is about the app the flow launched, Close app for any other app. A
  freshly booted emulator's launcher often shows one, and it would hide the app under test
  ([turning them off on CI](troubleshooting.md)).
- **Web flows** differ from Maestro's web support in a few ways, all listed in
  [Web](web.md#finding-elements): text is compared with its white space collapsed, `enabled`
  and the other states work, launch arguments are set before the page's scripts run, a
  double tap fires `dblclick`, a long press holds 0.8 s (Maestro: 3 s), and
  `scrollUntilVisible` scrolls the list the element is in, not only the window.
- **A lost connection to Speedrun's agent is made again** (the agent started again if it
  crashed), and the step that saw it runs again, up to twice per flow.

## Conditions take up to 7 s

A `when: visible` whose element is not there waits up to 7 s for it to show, as in
Maestro, counted from the end of the last command that touched the app. Several checks in a
row share that wait: the first one waits it out, the next ones read the screen once. A
`runFlow` counts as touching the app only when one of its commands did: a shared file of
checks that all came out false, or that only asserted, does not start the wait again.

Flows that dismiss popups "if they show" (notification prompts, ratings, surveys) after
every action spend most of their time there. If your popups show up early or not at all,
shorten the wait, then rerun the suite a few times to check that no popup is missed:

```sh
SPEEDRUN_CONDITION_TIMEOUT_MS=2000 speedrun test flows/
```

A condition can set its own wait with `timeout` (milliseconds, `${...}` allowed), for the one
popup that takes longer than the rest:

```yaml
- runFlow:
    when:
      visible: "Rate your experience"
      timeout: 10000
    commands:
      - tapOn: "Not now"
```

`timeout` is Speedrun's own field: Maestro does not know it and rejects a flow that uses it.
It works wherever a condition does (`runFlow` and `runScript`'s `when`, `repeat`'s `while`)
and is counted the same way as the default wait.

`assertVisible`, `extendedWaitUntil` and the lookups of `tapOn` and the like keep their own
timeouts (17 s, or the step's `timeout`), which `SPEEDRUN_CONDITION_TIMEOUT_MS` leaves alone.
They count the same way, from the end of the last command that touched the app, as in
Maestro: after a long `extendedWaitUntil`, the next lookup has what is left of its 17 s.
One that must find its element (not `optional`) still looks for at least 1 s: Maestro's
single look at the screen takes 0.5–2 s on a CI emulator, Speedrun's ~10 ms, and a screen
that draws once more after loading was caught mid-way.
