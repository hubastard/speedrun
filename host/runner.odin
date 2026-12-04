// Runs flow files (see flow.odin) on the agent, with the semantics flows are written for:
// element matching, lookup timeouts counted from the last interaction, conditions, env
// scopes, gestures and key codes. One agent round trip per hierarchy read, and a settle
// driven by frames and events instead of fixed sleeps and screenshot diffs.
package speedrun

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:text/regex"
import "core:time"
import "core:unicode/utf8"

LOOKUP_TIMEOUT_MS          :: 17_000
OPTIONAL_LOOKUP_TIMEOUT_MS :: 7_000
// What a lookup that must find its element has at least, its wait used up by the commands
// since the last that touched the app (issue #27: an assertVisible after an extendedWaitUntil
// of 20 s read the screen once, ~10 ms, as it drew once more after its data came). A lookup
// that finds its element returns at once.
LOOKUP_FLOOR_MS            :: 1_000
ANIMATION_TIMEOUT_MS       :: 15_000
MAX_RETRIES_ALLOWED        :: 3
// longPressOn holds past the app's long-press delay: 400 ms on Android (the device's
// "touch & hold delay", 1.5 s at most), 500 ms for iOS's recognizers, React Native and Flutter.
// A flow does not say how long; the 3 s `input swipe x y x y 3000` holds are mostly waiting.
SHEET_TAP_RETRIES          :: 3 // tap (iOS sheets and alerts): each waits for a change ~1 s
NEW_WINDOW_TAP_RETRIES     :: 2 // tap (Android, a window that had just come): each after NEW_WINDOW_TAP_PAUSE_MS
NEW_WINDOW_TAP_PAUSE_MS    :: 300
DISABLED_POLL_MS           :: 100 // tap: a disabled element read again this often until it turns on
DISABLED_WAIT_MS           :: 3_000 // tap: how long at most, then it taps anyway
UNLISTED_COVER_WAIT_MS     :: 1_500 // tap (iOS): a cover the hit test finds and the tree does not list
SCREEN_OVER_WAIT_MS        :: 2_000 // tap (Android): another screen over the element (screen_over), at most
STEADY_WAIT_MS             :: 1_500 // tap (web): the element still moving, at most
LONG_PRESS_APP_MS          :: 500
LONG_PRESS_MARGIN_MS       :: 700 // an app's own delay above the default: 800 ms seen, then the hold took it as a tap
MAX_RECONNECTS             :: 2 // per flow (run_list)
IOS_AGENT_LOG_LINES        :: 400 // of the agent's log in a failed flow's debug output
MAX_ERROR_DIALOGS          :: 3 // Android error dialogs answered per read (answer_error_dialog)
APP_READY_TIMEOUT_MS       :: 20_000 // a launched app's UI
APP_READY_SLICE_MS         :: 2_000

// ---- hierarchy ------------------------------------------------------------------------

H_Node :: struct {
	using node: Node,
	parent:     int,
	children:   [dynamic]int, // kept children only (after the bounds filter)
	kept:       bool,
	full_area:  f64, // iOS: the frame's area before clip_to_scroll_views cut it (0: not cut)
	full:       [4]i32, // iOS: left, top, right, bottom before the cut (when full_area > 0)
}

// The screen as flows see it: every window, nodes the system reports visible, minus those
// less than 10% on screen.
Hierarchy :: struct {
	nodes: [dynamic]H_Node,
	roots: [dynamic]int,
	order:     [dynamic]int, // aggregate(): pre-order of kept nodes
	hash:      u64, // for retryTapIfNoChange
	app_hash:  u64, // hash, the keyboard's window left out (it redraws on its own)
	content:   u64, // what the nodes are and say (class, text, description, id, flags), not where
	unsettled: bool, // iOS: the screen changed since the last settle ended
	stalled:   bool, // Android: a window's app did not answer the read, which has it in part
}

Record :: struct {
	seq:         int `json:"seq"`,
	path:        string `json:"path"`, // position in the flow: repeat iterations share it
	depth:       int `json:"depth"`,
	command:     string `json:"command"`,
	description: string `json:"description"`,
	status:      string `json:"status"`,
	duration_ms: f64 `json:"duration_ms"`,
	error:       string `json:"error,omitempty"`,
	start_ms:    i64 `json:"start_ms"`, // Unix time
	logs:        [dynamic]string `json:"logs,omitempty"`, // console.log lines of its scripts
	evaluated:   string `json:"evaluated,omitempty"`, // description with its ${...} values
}

Runner :: struct {
	new_window_touch:     bool, // Android: the last touch was the first in its window (one that had just come)
	keyboard_came:        bool, // Android: the last tap was not made, the keyboard come over its point (op_tap)
	keyboard_redo:        bool, // Android: tap is finding its element again after keyboard_came
	c:                    ^Conn,
	dev:                  ^Device, // platform, simulator (iOS app control goes through simctl)
	alloc:                mem.Allocator, // the run's lifetime
	screen_arena:         virtual.Arena, // strings of the latest hierarchy read
	h:                    Hierarchy,
	w, h_px:              i32, // display size (DeviceInfo.widthGrid/heightGrid)
	display:              [2]i32, // Android: the display's short and long sides (`wm size`), read once; -1: unknown
	env:                  [dynamic]map[string]string, // scopes, innermost last
	last_interaction:     time.Tick,
	regexes:              map[string]Rx,
	launchers:            map[string]string,
	records:              [dynamic]Record,
	depth:                int,
	path:                 string, // of the command being run
	debug:                bool, // SPEEDRUN_DEBUG: print every hierarchy read and shell command
	paced_typing:         bool, // SPEEDRUN_PACED_TYPING=1 (Android): each typed key once the one before changed the field
	warning:              string, // the running command succeeded, with this to say: WARNED
	trace:                Trace, // what debug prints, kept for a failed flow's logs/debug.log
	view:                 View, // console output (console.odin)
	reads, read_ms_total: f64,
	read_ms_recent:       [8]f64, // the last reads' durations (slow_read)
	settled_unread:       bool, // a settle ended and the screen was not read since
	react_native:         bool, // a settle saw the app's JavaScript threads run
	ios_app:              string, // iOS: the app launchApp started last
	flutter_apps:         map[string]bool, // iOS: apps built with Flutter (ios_flutter), by bundle id
	read_call:            int, // c.calls after the last read_screen (screen_current)
	read_at:              time.Tick,
	marks:                [dynamic]u64, // per node of the latest read: what it is, says, and its frame (untouched)
	prev_marks:           [dynamic]u64, // the read before's, sorted
	// JavaScript (js.odin)
	js:                   ^Js, // started on the first script
	env_gen, js_env_gen:  int, // env changes; the last one the engine has
	evals:                [dynamic]map[string]string, // ${...} values of each running command
	log_rec:              int, // record of the running command, for console.log (-1: none)
	log_node:             ^View_Node,
	script_dir:           string, // of the running runScript
	copied_text:          Maybe(string), // the scripts' maestro.copiedText
	api_level:            int, // Android, read when needed (system.odin)
	flow_dir:             string, // this flow's debug output folder ("" for none)
	recording:            Recording, // startRecording's, until stopRecording or the end
	location:             Location_Mock, // Android's mock location (setLocation, travel)
	notifications:        string, // iOS: "allow" or "deny" answers the notification alert (system.odin)
	settle_due:           bool, // a change's settle put off until a command needs the screen
	launch_due:           string, // the app launched, its UI not waited for yet (exec)
	long_press_ms:        i32, // how long longPressOn holds (long_press_ms proc), 0 until known
	condition_ms:         i64, // how long a `when:` waits (condition_timeout proc), 0 until known
	reconnects:           int, // the agent's connection lost and made again (run_list)
	launched:             string, // Android: the app launchApp launched last (answer_error_dialog)
	launched_label:       string, // its name, read when an error dialog first needs it
	css_read:             f64, // web: the read (r.reads) css_hits are for
	css_hits:             map[string][]bool, // web: per CSS selector, the nodes of that read it matches
}

Rx :: struct {
	pattern: string,
	parts:   []regex.Regular_Expression, // one, or its top-level alternatives in groups when too big for one
	literal: bool, // does not compile: matched as plain text
	empty:   bool, // matches an empty text, as most hints and descriptions are
}

// A failure message; nil means success.
Err :: Maybe(string)

SKIPPED :: "\x00skipped" // a command whose condition was false
AGENT_LOST :: "agent connection lost"
SUB_FLOW_FAILED :: "a command in the sub-flow failed"

// ---- entry ----------------------------------------------------------------------------

// Loads and runs `path`; `env` holds `-e KEY=VALUE` pairs. Writes per-command timings as
// JSON to `timings_path` if set. `plain`: one line per command even on a terminal.
// Returns false if the flow failed.
Flow_Result :: struct {
	name, file_path: string, // name: the flow's `name`, else its file name
	passed:          bool,
	error:           string, // the failing command's message
	duration_ms:     f64,
	start_unix_ms:   i64,
	tags:            []string,
	properties:      []Env_Pair,
	steps:           []Step, // every command, for --format html-detailed
}

Step :: struct {
	description, status, duration: string,
}

Run_Options :: struct {
	env:          []Env_Pair, // -e values
	device_id:    string, // MAESTRO_DEVICE_UDID
	shard_index:  int, // MAESTRO_SHARD_INDEX (0 when not sharded)
	timings_path: string, // --timings: this tool's per-command record
	plain:        bool, // one line per command instead of the live view
	silent:       bool, // a flow of a suite: no per-command output
	flow_dir:     string, // debug output folder of this flow ("" for none)
}

// Runs one flow file. The result's strings live in `alloc`.
run_flow :: proc(c: ^Conn, dev: ^Device, path: string, opts: Run_Options, alloc: mem.Allocator) -> (result: Flow_Result) {
	result.file_path = strings.clone(path, alloc)
	result.name = strings.clone(flow_file_name(path), alloc)
	result.start_unix_ms = time.to_unix_nanoseconds(time.now()) / 1_000_000
	arena: virtual.Arena
	_ = virtual.arena_init_growing(&arena)
	defer virtual.arena_destroy(&arena)
	run_alloc := virtual.arena_allocator(&arena)
	context.allocator = run_alloc

	flow, err := load_flow(path, run_alloc)
	if err != "" {
		if !opts.silent do fmt.eprintln(err)
		result.error = strings.clone(err, alloc)
		return
	}
	if flow.name != "" do result.name = strings.clone(flow.name, alloc)
	if flow.web && dev.platform != .Web {
		err := fmt.tprintf("%s is a web flow (url: %s): it runs in the browser, with --platform web", flow_file_name(path), flow.app_id)
		if !opts.silent do fmt.eprintln(err)
		result.error = strings.clone(err, alloc)
		return
	}
	result.tags = make([]string, len(flow.tags), alloc)
	for t, k in flow.tags do result.tags[k] = strings.clone(t, alloc)
	result.properties = make([]Env_Pair, len(flow.properties), alloc)
	for p, k in flow.properties do result.properties[k] = {strings.clone(p.key, alloc), strings.clone(p.value, alloc)}

	r := Runner {
		c       = c,
		dev     = dev,
		alloc   = run_alloc,
		debug   = os.get_env("SPEEDRUN_DEBUG", run_alloc) != "",
		paced_typing = os.get_env("SPEEDRUN_PACED_TYPING", run_alloc) == "1",
		env_gen  = 1,
		log_rec  = -1,
		flow_dir = opts.flow_dir,
	}
	_ = virtual.arena_init_growing(&r.screen_arena)
	defer virtual.arena_destroy(&r.screen_arena)
	defer trace_free(&r)
	defer js_stop(&r)
	defer location_stop_updates(&r)
	// A recording still running when the flow ends is stopped and kept.
	defer if r.recording.active do _ = stop_recording(&r)

	// The first read gives the display size (read_screen).
	if !read_screen(&r) {
		if !opts.silent do fmt.eprintln("could not read the screen")
		result.error = strings.clone("could not read the screen", alloc)
		return
	}

	// Env, in this order: -e values, MAESTRO_* shell variables not given with -e, the
	// defaults every flow gets, then the flow's own `env:` (define_env, below).
	push_scope(&r)
	scope := &r.env[0]
	for e in opts.env do scope[e.key] = e.value
	environ, _ := os.environ(run_alloc)
	for e in environ {
		k, _, v := strings.partition(e, "=")
		if strings.has_prefix(k, "MAESTRO_") && v != "" && k not_in scope do scope[k] = v
	}
	scope["MAESTRO_FILENAME"] = flow_file_name(path)
	if opts.device_id != "" do scope["MAESTRO_DEVICE_UDID"] = opts.device_id
	scope["MAESTRO_SHARD_ID"] = fmt.aprintf("%d", opts.shard_index + 1)
	scope["MAESTRO_SHARD_INDEX"] = fmt.aprintf("%d", opts.shard_index)

	// "Running on <emulator or simulator name>".
	device := dev.name
	if dev.platform == .Android {
		device = strings.trim_space(shell(&r, "getprop ro.boot.qemu.avd_name"))
		if device == "" do device = strings.trim_space(shell(&r, "getprop ro.product.model"))
	}
	view_init(&r, &flow, flow.name if flow.name != "" else flow_file_name(path), device, opts.plain || r.debug, opts.silent)

	start := time.tick_now()
	r.last_interaction = start
	ok := true
	if e, bad := define_env(&r, flow.env[:]).?; bad {
		if !opts.silent do fmt.eprintln(e)
		result.error = strings.clone(e, alloc)
		ok = false
	}
	if ok && len(flow.on_start) > 0 do ok = run_list(&r, flow.on_start[:], "s")
	if ok do ok = run_list(&r, flow.commands[:])
	if len(flow.on_complete) > 0 do ok = run_list(&r, flow.on_complete[:], "c") && ok
	total := us(start) / 1000
	result.passed = ok
	result.duration_ms = total
	result.steps = make([]Step, len(r.records), alloc)
	for rec, k in r.records {
		// "N. <description>", "850ms" / "1.2s".
		d := fmt.tprintf("%.1fs", rec.duration_ms / 1000) if rec.duration_ms >= 1000 else fmt.tprintf("%dms", int(rec.duration_ms))
		result.steps[k] = {
			fmt.aprintf("%d. %s", k + 1, rec.evaluated if rec.evaluated != "" else rec.description, allocator = alloc),
			strings.clone(rec.status, alloc),
			strings.clone(d, alloc),
		}
	}
	// The message only: the lines after it describe the screen, for the console.
	if !ok && result.error == "" {
		first, _, _ := strings.partition(failure_message(&r), "\n")
		result.error = strings.clone(first, alloc)
	}

	view_done(&r, fmt.tprintf(
		"%s in %s · %d commands · %d hierarchy reads, %.1f ms each",
		"✅ Flow passed" if ok else "❌ Flow failed", fmt_ms(total), len(r.records), int(r.reads),
		r.read_ms_total / max(r.reads, 1),
	))
	if opts.timings_path != "" {
		data, merr := json.marshal(r.records[:], {pretty = true}, run_alloc)
		if merr != nil || !write_file(opts.timings_path, data) do fmt.eprintln("could not write", opts.timings_path)
	}
	if opts.flow_dir != "" do write_flow_artifacts(&r, opts.flow_dir, ok)
	return
}

// The commands' names in commands.json, as tools reading it expect them (the YAML name is
// `description`'s source; tapOn with a point is tapOnPointV2Command there).
@(private = "file")
COMMANDS_JSON_NAMES :: [][2]string {
	{"tapOn", "tapOnElement"}, {"doubleTapOn", "tapOnElement"}, {"longPressOn", "tapOnElement"},
	{"assertVisible", "assertConditionCommand"}, {"assertNotVisible", "assertConditionCommand"},
	{"extendedWaitUntil", "assertConditionCommand"}, {"back", "backPressCommand"},
	{"hideKeyboard", "hideKeyboardCommand"}, {"hide keyboard", "hideKeyboardCommand"},
	{"inputText", "inputTextCommand"}, {"eraseText", "eraseTextCommand"}, {"pressKey", "pressKeyCommand"},
	{"scroll", "scrollCommand"}, {"scrollUntilVisible", "scrollUntilVisible"}, {"swipe", "swipeCommand"},
	{"waitForAnimationToEnd", "waitForAnimationToEndCommand"}, {"openLink", "openLinkCommand"},
	{"launchApp", "launchAppCommand"}, {"stopApp", "stopAppCommand"}, {"killApp", "killAppCommand"},
	{"clearState", "clearStateCommand"}, {"clearKeychain", "clearKeychainCommand"},
	{"runFlow", "runFlowCommand"}, {"repeat", "repeatCommand"}, {"retry", "retryCommand"},
	{"takeScreenshot", "takeScreenshotCommand"}, {"evalScript", "evalScriptCommand"},
	{"runScript", "runScriptCommand"}, {"assertTrue", "assertConditionCommand"},
	{"copyTextFrom", "copyTextCommand"}, {"setClipboard", "setClipboardCommand"},
	{"pasteText", "pasteTextCommand"}, {"setPermissions", "setPermissionsCommand"},
	{"inputRandomText", "inputRandomTextCommand"}, {"inputRandomNumber", "inputRandomTextCommand"},
	{"inputRandomEmail", "inputRandomTextCommand"}, {"inputRandomPersonName", "inputRandomTextCommand"},
	{"inputRandomCityName", "inputRandomTextCommand"}, {"inputRandomCountryName", "inputRandomTextCommand"},
	{"inputRandomColorName", "inputRandomTextCommand"}, {"setOrientation", "setOrientationCommand"},
	{"setAirplaneMode", "setAirplaneModeCommand"}, {"toggleAirplaneMode", "toggleAirplaneModeCommand"},
	{"setDarkMode", "setDarkModeCommand"}, {"toggleDarkMode", "toggleDarkModeCommand"},
	{"assertDarkMode", "assertDarkModeCommand"}, {"assertLightMode", "assertLightModeCommand"},
	{"assertScreenshot", "assertScreenshotCommand"}, {"startRecording", "startRecordingCommand"},
	{"stopRecording", "stopRecordingCommand"}, {"addMedia", "addMediaCommand"},
	{"setLocation", "setLocationCommand"}, {"travel", "travelCommand"},
}

// The flow's debug output, in the artifacts layout tools expect: commands.json (each
// command under its name there, with its status, start and duration), logs/speedrun.log, and
// on failure screenshots/final.png (and on iOS logs/ios-agent.log).
@(private = "file")
write_flow_artifacts :: proc(r: ^Runner, dir: string, passed: bool) {
	if !make_dirs(fmt.tprintf("%s/logs", dir)) {
		fmt.eprintln("could not create", dir)
		return
	}
	Meta :: struct {
		status:         string `json:"status"`,
		timestamp:      i64 `json:"timestamp"`,
		duration:       i64 `json:"duration"`,
		sequenceNumber: int `json:"sequenceNumber"`,
		error:          string `json:"error,omitempty"`,
	}
	Entry :: struct {
		command:  map[string]map[string]string `json:"command"`,
		metadata: Meta `json:"metadata"`,
	}
	entries := make([]Entry, len(r.records), context.temp_allocator)
	log := strings.builder_make(context.temp_allocator)
	for rec, k in r.records {
		name := rec.command
		for pair in COMMANDS_JSON_NAMES do if pair[0] == rec.command do name = pair[1]
		fields := make(map[string]string, 1, context.temp_allocator)
		fields["description"] = rec.description
		cmd := make(map[string]map[string]string, 1, context.temp_allocator)
		cmd[name] = fields
		entries[k] = {cmd, {rec.status, rec.start_ms, i64(rec.duration_ms), rec.seq, rec.error}}
		fmt.sbprintf(&log, "%s%s %s (%.0f ms)\n", strings.repeat("  ", rec.depth, context.temp_allocator), rec.description, rec.status, rec.duration_ms)
		for line in rec.logs do fmt.sbprintf(&log, "JsConsole: %s\n", line)
		if rec.error != "" do fmt.sbprintf(&log, "%s\n", rec.error)
	}
	if data, err := json.marshal(entries, {pretty = true}, context.temp_allocator); err == nil {
		write_file(fmt.tprintf("%s/commands.json", dir), data)
	}
	write_file(fmt.tprintf("%s/logs/speedrun.log", dir), transmute([]byte)strings.to_string(log))
	if !passed {
		if png, ok := op_screenshot(r.c, context.temp_allocator); ok {
			make_dirs(fmt.tprintf("%s/screenshots", dir))
			write_file(fmt.tprintf("%s/screenshots/final.png", dir), png)
		}
		header := fmt.tprintf("speedrun %s, %s: the end of the flow's trace (what SPEEDRUN_DEBUG=1 prints), in local time.\n> and < mark each command's start and end; a read line, a change in what the screen says (in its texts alone: once a second at most, except in the 2 s after an action), its first texts, then those it did not say at the last read line (new:).\n\n", VERSION, platform_title(r.dev.platform))
		write_file(fmt.tprintf("%s/logs/debug.log", dir), transmute([]byte)strings.concatenate({header, trace_text(r)}, context.temp_allocator))
		// iOS: the end of the agent's log (xcodebuild's output: the agent's lines, a crash),
		// and after a lost agent, the end of the one before the restart: why it was lost.
		if r.dev.platform == .IOS {
			logs := [2][2]string{{ios_runner_log(r.dev.port), "ios-agent.log"}, {ios_runner_prev_log(r.dev.port), "ios-agent-before-restart.log"}}
			for l, k in logs {
				if k == 1 && r.reconnects == 0 do continue
				if data, err := os.read_entire_file(l[0], context.temp_allocator); err == nil {
					lines := collapse_repeats(strings.split_lines(string(data), context.temp_allocator))
					end := strings.join(lines[max(len(lines) - IOS_AGENT_LOG_LINES, 0):], "\n", context.temp_allocator)
					write_file(fmt.tprintf("%s/logs/%s", dir, l[1]), transmute([]byte)end)
				}
			}
		}
	}
}

// XCTest logs a line for each snapshot ("t =   418.06s Find the Application 'com.app'"), ~20
// a second while a lookup waits: the last 400 lines of the agent's log covered 22 s. A run of
// lines that differ only in their time is kept as its first, then a line saying how many more
// came, until when. In the temp allocator.
collapse_repeats :: proc(lines: []string) -> []string {
	what :: proc(line: string) -> string {
		t := strings.trim_left_space(line)
		if !strings.has_prefix(t, "t =") do return line
		_, _, rest := strings.partition(strings.trim_left_space(t[3:]), " ")
		return rest
	}
	out := make([dynamic]string, 0, len(lines), context.temp_allocator)
	for k := 0; k < len(lines); {
		end := k + 1
		w := what(lines[k])
		if w != lines[k] do for end < len(lines) && what(lines[end]) == w do end += 1
		append(&out, lines[k])
		if end - k > 1 {
			last := strings.trim_left_space(lines[end - 1])
			at, _, _ := strings.partition(strings.trim_left_space(last[3:]), " ")
			append(&out, fmt.tprintf("    (%d more until t = %s)", end - k - 1, at))
		}
		k = end
	}
	return out[:]
}

// A description with its ${...} evaluated, as messages show them (the live view shows them
// as written); as written when they do not evaluate.
evaluated :: proc(r: ^Runner, description: string) -> string {
	if v, err := eval(r, description); err == nil do return v
	return description
}

// The message of the command that failed: the last failed one that is not a container
// reporting its sub-command's failure.
@(private = "file")
failure_message :: proc(r: ^Runner) -> string {
	msg := ""
	for rec in r.records {
		if rec.status == "FAILED" && rec.error != "" && rec.error != SUB_FLOW_FAILED do msg = rec.error
	}
	return msg
}

@(private = "file")
os_base :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	return path[i + 1:] if i >= 0 else path
}

write_file :: proc(path: string, data: []byte) -> bool {
	return os.write_entire_file(path, data) == nil
}

// ---- command list ---------------------------------------------------------------------

// Runs commands in order. A failing command fails the list unless it is optional (then it
// is a warning); a false condition skips a command. `mutated` is set when a command
// completed that may have changed the screen.
run_list :: proc(r: ^Runner, cmds: []Cmd, section := "", mutated: ^bool = nil) -> (ok: bool) {
	parent := r.path
	defer r.path = parent
	view_section(r, section)
	for &c, k in cmds {
		seq := len(r.records)
		node := r.view.nodes[&c]
		if node == nil { 	// not reachable from the flow tree: still shown, never a crash
			node = new(View_Node, r.alloc)
			node.cmd, node.depth, node.desc = &c, r.depth, command_description(r, &c)
		}
		r.path = fmt.aprintf("%s/%s%d", parent, section, k, allocator = r.alloc)
		append(&r.records, Record{
			seq = seq, path = r.path, depth = r.depth, command = c.name, description = node.desc,
			start_ms = time.to_unix_nanoseconds(time.now()) / 1_000_000,
		})
		view_started(r, node)
		trace_keep(r, fmt.tprintf("%s> %s", strings.repeat("  ", r.depth, context.temp_allocator), node.desc))
		reads := r.reads
		t := time.tick_now()
		r.depth += 1
		// A command's scripts are evaluated once, before it runs: its ${...} values are kept
		// while it runs (a lookup polling the screen does not run them again).
		append(&r.evals, nil)
		saved_rec, saved_node := r.log_rec, r.log_node
		r.log_rec, r.log_node = seq, node
		r.warning = ""
		mutating, err := exec(r, &c)
		// The agent's connection lost (it crashed, or closed it on an error, as a just-booted
		// CI simulator has shown): connected again, the agent started again if it has to be,
		// and the command run again. A sub-flow's or a repeat's own commands are.
		if msg, failed := err.?; failed && msg == AGENT_LOST && r.reconnects < MAX_RECONNECTS {
			#partial switch _ in c.data {
			case Run_Flow, Repeat, Retry:
			case:
				r.reconnects += 1
				if reconnect(r) do mutating, err = exec(r, &c)
			}
		}
		rec := &r.records[seq]
		// evalScript's description is its script as written (EvalScriptCommand keeps it).
		if _, is_eval := c.data.(Eval_Script); !is_eval && strings.contains(rec.description, "${") {
			rec.evaluated = evaluated(r, rec.description)
		}
		r.log_rec, r.log_node = saved_rec, saved_node
		pop(&r.evals)
		r.depth -= 1
		rec.duration_ms = us(t) / 1000
		msg, failed := err.?
		switch {
		case !failed && r.warning != "":
			rec.status, rec.error = "WARNED", r.warning
		case !failed:
			rec.status = "COMPLETED"
		case msg == SKIPPED:
			rec.status = "SKIPPED"
		case c.optional:
			rec.status, rec.error = "WARNED", msg
		case:
			rec.status, rec.error = "FAILED", msg
		}
		r.warning = ""
		if mutating do r.last_interaction = time.tick_now()
		if mutating && rec.status == "COMPLETED" && mutated != nil do mutated^ = true
		first_line, _, _ := strings.partition(rec.error, "\n")
		trace_keep(r, fmt.tprintf("%s< %s %s (%.0f ms, %.0f reads)%s%s", strings.repeat("  ", r.depth, context.temp_allocator), node.desc, rec.status, rec.duration_ms, r.reads - reads, ": " if first_line != "" else "", first_line))
		node.ms, node.error = rec.duration_ms, rec.error
		switch rec.status {
		case "COMPLETED": node.status = .Completed
		case "SKIPPED":   node.status = .Skipped
		case "WARNED":    node.status = .Warned
		case:             node.status = .Failed
		}
		view_finished(r, node)
		if rec.status == "FAILED" do return false
	}
	return true
}

// A new connection to the agent, started again if it does not answer.
@(private = "file")
reconnect :: proc(r: ^Runner) -> bool {
	net.close(r.c.sock)
	t := time.tick_now()
	if err := device_restart(r.dev); err != "" {
		note(r, "agent restart failed: %s", err)
		return false
	}
	c, ok := connect(agent_port(r.dev))
	debug_step(r, "reconnect", &t)
	if !ok do return false
	r.c^ = c
	return true
}

// ---- commands -------------------------------------------------------------------------

// The waits put off (exec): the launched app's UI, then a settle.
pay_due :: proc(r: ^Runner) -> Err {
	if !r.settle_due && r.launch_due == "" do return nil
	no_change := i32(SETTLE_NO_CHANGE_MS)
	if app := r.launch_due; app != "" {
		t := time.tick_now()
		// Android: in slices, each followed by a read, which answers an error dialog hiding
		// the app (answer_error_dialog).
		slice := i32(APP_READY_TIMEOUT_MS) if r.dev.platform != .Android else APP_READY_SLICE_MS
		ready: bool
		for waited: i32 = 0; waited < APP_READY_TIMEOUT_MS && !ready; waited += slice {
			if waited > 0 && !read_screen(r) do return AGENT_LOST
			ok: bool
			ready, ok = op_launched(r.c, app, slice, r.alloc)
			if !ok do return AGENT_LOST
		}
		debug_step(r, "app ready", &t)
		r.launch_due = "" // kept until here: a command run again after a lost connection waits
		if !ready && r.dev.platform == .Web do return fmt.aprintf("%s did not load within %d s", app, APP_READY_TIMEOUT_MS / 1000, allocator = r.alloc)
		if !ready do return fmt.aprintf("%s did not come to the foreground", app, allocator = r.alloc)
		// Android: with the app's window up, a screen unchanged since the launch was the
		// app's already (stopApp: false), with nothing to wait for.
		if r.dev.platform != .IOS do no_change = 0
	}
	r.settle_due = false
	return settle(r, no_change_ms = no_change)
}

// Executes one command. `mutating` = it may have changed the screen (the lookup timeout
// clock restarts). `err` is empty on success, SKIPPED, or the failure.
@(private = "file")
exec :: proc(r: ^Runner, c: ^Cmd) -> (mutating: bool, err: Err) {
	// A settle put off (Android's dark mode restarting the apps) is paid by the first command
	// that reads or touches the screen. So is the wait for an app's UI after launchApp (it
	// returns once the app is asked to start): commands that do not touch the screen run while
	// the app starts.
	if r.settle_due || r.launch_due != "" {
		switch _ in c.data {
		case Device_Mode, Set_Permissions, Set_Location, Travel, Add_Media, Start_Recording,
		     Stop_Recording, Eval_Script, Run_Script, Set_Clipboard, Run_Flow, Repeat, Retry:
		case Launch_App, App_Cmd, Tap, Assert, Input_Text, Erase_Text, Key_Press, Navigate,
		     Scroll_Until, Swipe, Wait_Animation, Open_Link, Screenshot, Copy_Text, Paste_Text,
		     Input_Random, Set_Orientation, Assert_Screenshot:
			pay_due(r) or_return
		}
	}
	switch d in c.data {
	case Launch_App:
		app := eval(r, d.app_id) or_return
		perms := d.permissions[:] if d.has_permissions else DEFAULT_PERMISSIONS
		args := eval_launch_arguments(r, d.arguments[:]) or_return
		// In this order: clear the keychain, clear the state, set the permissions, launch
		// (stopping the app first unless stopApp: false). launchApp returns once the app is
		// asked to start (`simctl launch` returns once the process starts, `am start` once the
		// activity is requested). The next command that needs the screen waits for the app's
		// UI, then settles (exec): a tap during the launch would be ignored, and a swipe could
		// land on the home screen.
		// Web (Maestro's CdpWebDriver): the site's data cleared, the arguments set as globals of
		// the page, then its url opened; stopApp, the keychain and permissions do not apply.
		if r.dev.platform == .Web {
			t := time.tick_now()
			if d.clear_state && !op_web_clear(r.c, app) do return true, AGENT_LOST
			if len(args) > 0 && !op_web_globals(r.c, args) do return true, AGENT_LOST
			msg, ok := op_web_navigate(r.c, app, r.alloc)
			if !ok do return true, AGENT_LOST
			debug_step(r, "open", &t)
			if msg != "" do return true, msg
			r.launch_due = strings.clone(app, r.alloc)
			return true, nil
		}
		if r.dev.platform == .IOS {
			ios_motion_start(r.dev, args) // in the background, waited for before the launch
			if d.clear_keychain {
				if out, ok := simctl("keychain", r.dev.udid, "reset"); !ok do return true, out
			}
			t := time.tick_now()
			if d.clear_state {
				values := make([]Env_Pair, len(perms), context.temp_allocator)
				for p, i in perms do values[i] = {p.key, eval(r, p.value) or_return}
				ios_clear_state(r, app, notification_answer(values)) or_return
			}
			debug_step(r, "clear state", &t)
			set_permissions(r, app, perms) or_return
			debug_step(r, "permissions", &t)
			// Just reinstalled, the app is not running.
			if d.stop_app && !d.clear_state do simctl("terminate", r.dev.udid, app)
			debug_step(r, "terminate", &t)
			ios_motion_wait(r.dev)
			debug_step(r, "reduce motion", &t)
			if !op_mark(r.c) do return true, AGENT_LOST
			cmd := make([dynamic]string, 0, 3 + 2 * len(args), context.temp_allocator)
			append(&cmd, "launch", r.dev.udid, app)
			append(&cmd, ..ios_launch_arguments(args))
			append(&cmd, ..ios_animation_arguments(args))
			if out, ok := simctl_env(ios_launch_env(), ..cmd[:]); !ok do return true, out
			debug_step(r, "simctl launch", &t)
			r.launch_due = strings.clone(app, r.alloc)
			r.ios_app = r.launch_due
			return true, nil
		}
		if d.clear_state do _ = shell(r, "pm clear %s", app)
		set_permissions(r, app, perms) or_return
		if d.stop_app do _ = shell(r, "am force-stop %s", app)
		comp := launcher(r, app) or_return
		if !op_mark(r.c) do return true, AGENT_LOST
		if err := android_launch(r, comp, args); err != nil do return true, err
		r.launch_due = strings.clone(app, r.alloc)
		if r.launched != app do r.launched, r.launched_label = r.launch_due, ""
		return true, nil
	case App_Cmd:
		app := eval(r, d.app_id) or_return
		if r.dev.platform == .Web {
			// Web: only clearState does something (stopApp and killApp do not, as in Maestro).
			if d.op == .Clear_State && !op_web_clear(r.c, app) do return true, AGENT_LOST
			return true, nil
		}
		if r.dev.platform == .IOS {
			// killApp is stopApp on iOS (no process death there).
			if d.op == .Clear_State do return true, ios_clear_state(r, app)
			simctl("terminate", r.dev.udid, app)
			return true, nil
		}
		switch d.op {
		case .Stop:        _ = shell(r, "am force-stop %s", app)
		case .Kill:        _ = shell(r, "am kill %s", app)
		case .Clear_State: if strings.trim_space(shell(r, "pm path %s", app)) != "" do _ = shell(r, "pm clear %s", app)
		}
		return true, nil
	case Tap:
		return true, tap(r, c, d)
	case Assert:
		timeout := i64(LOOKUP_TIMEOUT_MS)
		if t, has := d.timeout.?; has do timeout = parse_timeout(r, t) or_return
		met := condition_met(r, d.cond, c.optional, timeout, 0 if c.optional else LOOKUP_FLOOR_MS) or_return
		if !met do return false, fmt.aprintf("Assertion is false: %s\n%s", evaluated(r, condition_description(d.cond)), screen_summary(r), allocator = r.alloc)
		return false, nil
	case Input_Text:
		return true, type_text(r, eval(r, d.text) or_return)
	case Erase_Text:
		res, ok := op_erase(r.c, i32(d.count))
		if !ok do return true, AGENT_LOST
		if res.inject_path == .None do return true, nil // the field was empty: nothing changed
		return true, settle(r, no_change_ms = SETTLE_TYPED_NO_CHANGE_MS)
	case Key_Press:
		if _, ok := op_key(r.c, d.keycode); !ok do return true, AGENT_LOST
		return true, settle(r)
	case Navigate:
		switch d {
		case .Back:
			if r.dev.platform == .IOS do return true, nil // no back key: a no-op
			if _, ok := op_key(r.c, KEYCODE_BACK); !ok do return true, AGENT_LOST
			return true, settle(r)
		case .Hide_Keyboard:
			if r.dev.platform == .IOS do return true, ios_hide_keyboard(r)
			if r.dev.platform == .Web do return true, nil // no keyboard on screen (Maestro: a no-op)
			gone, e := android_hide_keyboard(r)
			if e != nil do return true, e
			if !gone do return true, "Couldn't hide the keyboard"
			return true, nil
		case .Scroll:
			return true, swipe_points(r, r.w / 2, r.h_px / 2, r.w / 2, i32(f32(r.h_px) * 0.1), 400, nil)
		case .Clear_Keychain:
			if r.dev.platform == .IOS {
				if out, ok := simctl("keychain", r.dev.udid, "reset"); !ok do return true, out
				return true, nil
			}
			return false, nil // iOS only: a no-op on Android
		}
	case Scroll_Until:
		return true, scroll_until(r, c, d)
	case Swipe:
		return true, swipe(r, c, d)
	case Wait_Animation:
		timeout := i64(ANIMATION_TIMEOUT_MS)
		if t, has := d.timeout.?; has do timeout = parse_timeout(r, t) or_return
		if !op_mark(r.c) do return true, AGENT_LOST
		s, ok := op_settle(r.c, SETTLE_QUIET_MS, 0, i32(timeout))
		if !ok do return true, AGENT_LOST
		_ = s
		return true, nil
	case Open_Link:
		link := eval(r, d.link) or_return
		// Web: the page opens it (Maestro adds https:// to a link without a scheme).
		if r.dev.platform == .Web {
			url := link if strings.has_prefix(link, "http") else strings.concatenate({"https://", link}, r.alloc)
			msg, ok := op_web_navigate(r.c, url, r.alloc)
			if !ok do return true, AGENT_LOST
			if msg != "" do return true, msg
			return true, settle(r)
		}
		// The settle measures from the link's opening (MARK), as launchApp's: else from the
		// last action, often a minute before, whose quiet window was long past, and it ended at
		// once on the screen from before the link (issue #21).
		// iOS opens every link the same way (browser and autoVerify do not apply there).
		if r.dev.platform == .IOS {
			if !op_mark(r.c) do return true, AGENT_LOST
			if out, ok := simctl("openurl", r.dev.udid, link); !ok do return true, out
			return true, settle(r)
		}
		browser := ""
		if d.browser {
			// Chrome, else Firefox, else the default handler.
			packages := shell(r, "pm list packages")
			for p in ([]string{"com.android.chrome", "org.mozilla.firefox"}) {
				if strings.contains(packages, fmt.tprintf("package:%s\n", p)) || strings.has_suffix(strings.trim_space(packages), p) {
					browser = p
					break
				}
			}
		}
		if !op_mark(r.c) do return true, AGENT_LOST
		android_open_link(r, link, browser)
		settle(r) or_return
		if d.auto_verify do auto_verify(r, eval(r, d.app_id) or_return) or_return
		return true, nil
	case Run_Flow:
		if cond, has := d.cond.?; has {
			met := condition_met(r, cond, c.optional, condition_limit(r, cond) or_return) or_return
			if !met do return false, SKIPPED
		}
		return run_sub(r, d.sub)
	case Repeat:
		max_runs := max(int)
		if t, has := d.times.?; has {
			s := eval(r, t) or_return
			v, ok := strconv.parse_f64(strings.trim_space(s))
			if !ok do return false, fmt.aprintf("repeat: `times` must be a number, got `%s`", s, allocator = r.alloc)
			max_runs = int(v)
		}
		runs := 0
		node := r.view.nodes[c]
		for runs < max_runs {
			if cond, has := d.cond.?; has {
				// RepeatCommand.checkCondition evaluates its scripts again each time.
				clear(&r.evals[len(r.evals) - 1])
				met := condition_met(r, cond, c.optional, condition_limit(r, cond) or_return) or_return
				if !met do break
			}
			if runs > 0 do view_reset(node.children[:])
			m, e := run_sub(r, Sub_Flow{commands = d.commands})
			mutating = mutating || m
			if e != nil do return mutating, e
			runs += 1
			node.runs = runs
		}
		if runs == 0 do return false, SKIPPED
		return mutating, nil
	case Retry:
		s := eval(r, d.max_retries) or_return
		retries, ok := strconv.parse_int(strings.trim_space(s))
		if !ok do retries = 1
		retries = min(retries, MAX_RETRIES_ALLOWED)
		node := r.view.nodes[c]
		for attempt := 0; ; attempt += 1 {
			if attempt > 0 {
				view_reset(node.on_start[:])
				view_reset(node.children[:])
				view_reset(node.on_complete[:])
			}
			m, e := run_sub(r, d.sub)
			mutating = mutating || m
			if e == nil || attempt >= retries do return mutating, e
		}
	case Screenshot:
		file := command_output(r, "takeScreenshot", eval(r, d.path) or_return, ".png") or_return
		png := screenshot(r, d.crop_on, c.optional) or_return
		if !write_file(file, png) do return false, fmt.aprintf("cannot write %s", file, allocator = r.alloc)
		return false, nil
	case Assert_Screenshot:
		return false, assert_screenshot(r, c, d)
	case Start_Recording:
		return false, start_recording(r, command_output(r, "startRecording", eval(r, d.path) or_return, ".mp4") or_return)
	case Stop_Recording:
		return false, stop_recording(r)
	case Add_Media:
		return true, add_media(r, d.files[:])
	case Set_Location:
		lat_s, lon_s := eval(r, d.latitude) or_return, eval(r, d.longitude) or_return
		lat, lat_ok := strconv.parse_f64(strings.trim_space(lat_s))
		lon, lon_ok := strconv.parse_f64(strings.trim_space(lon_s))
		if !lat_ok || !lon_ok do return true, fmt.aprintf("setLocation: not a latitude and longitude: %s, %s", lat_s, lon_s, allocator = r.alloc)
		return true, set_location(r, lat, lon)
	case Travel:
		return true, travel(r, d)
	case Eval_Script:
		// Scripts can make requests that change the app: mutating.
		_ = eval(r, d.script) or_return
		return true, nil
	case Run_Script:
		if cond, has := d.cond.?; has {
			met := condition_met(r, cond, c.optional, condition_limit(r, cond) or_return) or_return
			if !met do return false, SKIPPED
		}
		// Its env on top of the current one, for this script only (runInSubScope).
		push_scope(r)
		defer pop_scope(r)
		define_env(r, d.env[:]) or_return
		saved := r.script_dir
		r.script_dir = d.dir
		defer r.script_dir = saved
		_ = js_run(r, d.script) or_return
		return true, nil
	case Copy_Text:
		el := find_element(r, d.sel, c.optional, -1) or_return
		n := r.h.nodes[el]
		// The element's text: text, hint, accessibility text, error (else empty).
		text := n.text
		if text == "" do text = n.hint
		if text == "" do text = n.desc
		if text == "" do text = n.error
		return false, set_copied_text(r, strings.clone(text, r.alloc))
	case Set_Clipboard:
		return false, set_copied_text(r, eval(r, d.text) or_return)
	case Paste_Text:
		text, has := r.copied_text.?
		if !has do return true, nil
		return true, type_text(r, text)
	case Set_Permissions:
		// Behind the scenes: the screen does not change.
		return false, set_permissions(r, eval(r, d.app_id) or_return, d.permissions[:])
	case Input_Random:
		return true, type_text(r, js_random(r, d.kind, d.length) or_return)
	case Set_Orientation:
		return true, set_orientation(r, eval(r, d.orientation) or_return)
	case Device_Mode:
		return device_mode(r, d.op)
	}
	return false, "unhandled command"
}

type_text :: proc(r: ^Runner, text: string) -> Err {
	res, skipped, focused, input, input_wait_us, check, ok := op_type(r.c, text, r.alloc, paced = r.paced_typing && r.dev.platform == .Android)
	if !ok do return AGENT_LOST
	n, chars := check.missed, "character" if check.missed == 1 else "characters"
	switch check.status {
	case .None:
	case .Unread:       note(r, "typing not checked: the field did not answer the read of its text")
	case .No_Service:   note(r, "typing not checked: speedrun's key service (an accessibility service the run turns on) is not up, so neither this check nor Backspace through the field works")
	case .No_Connection: note(r, "typing not checked: the key service has no input connection to the field")
	case .As_Typed:     note(r, "typing checked: the field holds the text typed")
	case .Other:        note(r, "typing checked: the field holds other text (an app that changes what is typed): left as it is")
	case .Elsewhere:    note(r, "the field missed %d %s, and the input focus is on another field: left as it is", n, chars)
	case .Cursor:       note(r, "the field missed %d %s, and its cursor is not after the typed text: left as it is", n, chars)
	case .Unread_After: note(r, "typing not checked: the field's text could not be read after the keys")
	case .Put_In:       note(r, "the field missed %d %s: put in through its connection, it holds the text typed", n, chars)
	case .Still:        note(r, "the field missed %d %s: put in through its connection (%d), and it still differs", n, chars, check.put_in)
	case .No_Replace:   note(r, "the field missed %d %s, and the key service could not put them in", n, chars)
	}
	#partial switch input {
	case .Waited:    note(r, "typing waited %d ms for the keyboard to start on the field", input_wait_us / 1000)
	case .Timed_Out: note(r, "the keyboard did not start on the field in %d ms: typed anyway", input_wait_us / 1000)
	}
	if !focused {
		note(r, "no text field had the input focus")
		r.warning = "No text field had the input focus, so the text may have gone nowhere: did the tap on the field before it land?"
	}
	if res.inject_path == .None do return nil
	if skipped > 0 {
		return fmt.aprintf("Could not type \"%s\": %d characters have no key sequence, and no editable field has the input focus to insert them into", text, skipped, allocator = r.alloc)
	}
	return settle(r, no_change_ms = SETTLE_TYPED_NO_CHANGE_MS)
}

// iOS: whether the app is built with Flutter, its bundle holding Flutter.framework (asked of
// simctl once per app and run).
@(private = "file")
ios_flutter :: proc(r: ^Runner, app: string) -> bool {
	if app == "" do return false
	if r.flutter_apps.allocator.procedure == nil do r.flutter_apps = make(map[string]bool, 4, r.alloc)
	if v, known := r.flutter_apps[app]; known do return v
	out, ok := simctl("get_app_container", r.dev.udid, app)
	v := ok && os.exists(fmt.tprintf("%s/Frameworks/Flutter.framework", strings.trim_space(out)))
	r.flutter_apps[strings.clone(app, r.alloc)] = v
	return v
}

// Android hideKeyboard: BACK, then gone = false if the keyboard is still up KEYBOARD_GONE_MS
// after it: on a team's CI the settle after it ended 47 ms in, before the keyboard had started
// to go, and the one read then still showed it.
// A keyboard that went after the settle is settled again: the app takes it in after (its
// layout, then React Native's keyboardDidHide), and until then a React Native ScrollView took
// the next tap as the one that dismisses the keyboard, and the tap was lost (issue #26).
// No keyboard up: one coming to a focused field (tapped just before, the keyboard app slow to
// start on a loaded emulator) is waited for, up to KEYBOARD_COME_MS; with none, there is
// nothing to hide, and no BACK, which took the app back a screen.
android_hide_keyboard :: proc(r: ^Runner) -> (gone: bool, err: Err) {
	if !read_screen(r) do return false, AGENT_LOST
	if !keyboard_up(r) {
		t := time.tick_now()
		for typing(r) && !keyboard_up(r) && time.tick_since(t) < KEYBOARD_COME_MS * time.Millisecond {
			time.sleep(50 * time.Millisecond)
			if !read_screen(r) do return false, AGENT_LOST
		}
		if !keyboard_up(r) {
			note(r, "no keyboard up: nothing to hide")
			return true, nil
		}
		note(r, "the keyboard came %.0f ms after the command started", us(t) / 1000)
	}
	if _, ok := op_key(r.c, KEYCODE_BACK); !ok do return false, AGENT_LOST
	settle(r) or_return
	t := time.tick_now()
	outlasted := false
	for {
		if !read_screen(r) do return false, AGENT_LOST
		if !keyboard_up(r) {
			if outlasted {
				note(r, "the keyboard went %.0f ms after the settle: settling again", us(t) / 1000)
				settle(r, no_change_ms = KEYBOARD_GONE_SETTLE_MS) or_return
			}
			return true, nil
		}
		outlasted = true
		if time.duration_milliseconds(time.tick_since(t)) >= KEYBOARD_GONE_MS do return false, nil
		time.sleep(50 * time.Millisecond)
	}
}

// Android: a keyboard is up, its window in the last read (keyboard_window), whatever the
// keyboard app.
keyboard_up :: proc(r: ^Runner) -> bool {
	for root, i in r.h.roots {
		end := r.h.roots[i + 1] if i + 1 < len(r.h.roots) else len(r.h.nodes)
		if keyboard_window(r, root, end) do return true
	}
	return false
}

// iOS hideKeyboard: how long a keyboard that moves is waited for, read every
// KEYBOARD_MOVE_POLL_MS (one going away takes ~0.3 s).
KEYBOARD_HIDE_WAIT_MS :: 800
KEYBOARD_MOVE_POLL_MS :: 60

// iOS hideKeyboard: past the keyboard's introduction, then a short swipe up, and if the
// keyboard is still there, one to the left, as in Maestro. A keyboard still up fails the
// command: a screen without a scroll view that dismisses it on drag (React Native's default)
// keeps it.
// A Flutter app (ios_flutter) closes the keyboard on no drag, and on no tap outside unless the
// app asks; and the second swipe, shorter than its touch slop, is a tap at the screen's center
// there (it focused the field under it, Flutter Bench). So its keyboard's Done key is pressed
// instead, iOS's own key for ending an edit (Flutter's single-line fields ask for one): a
// multiline field or a number pad has none, and the command fails.
@(private = "file")
ios_hide_keyboard :: proc(r: ^Runner) -> Err {
	if !read_screen(r) do return AGENT_LOST
	intro := compile(r, "Speed up your typing by sliding your finger across the letters to compose a word.*") or_return
	cont := compile(r, "Continue") or_return
	for &n in r.h.nodes do if n.kept && has_bounds(n) && rx_full(intro, n.text) {
		y := n.top + (n.bottom - n.top) / 2
		if y < r.h_px / 2 do break
		for &b in r.h.nodes do if b.kept && has_bounds(b) && rx_full(cont, b.text) && b.top + (b.bottom - b.top) / 2 > y {
			if _, ok := op_press(r.c, b.left + (b.right - b.left) / 2, b.top + (b.bottom - b.top) / 2, IOS_FRAME_TAP_MS); !ok do return AGENT_LOST
			settle(r) or_return
			break
		}
		break
	}
	// The keyboard element, or its delete key (the number pad's has another id).
	keyboard_frame :: proc(r: ^Runner) -> (shown: bool, frame: [4]i32, err: Err) {
		if !read_screen(r) do return false, {}, AGENT_LOST
		for &n in r.h.nodes do if n.kept && (n.class == "Keyboard" || n.id == "delete") do return true, {n.left, n.top, n.right, n.bottom}, nil
		return false, {}, nil
	}
	// Still up: after a swipe, read again a moment later, and while the keyboard moves (the
	// settle after a swipe leaves animations out): one going away reads as up, without keys.
	keyboard_shown :: proc(r: ^Runner) -> (shown: bool, err: Err) {
		at: [4]i32
		shown, at = keyboard_frame(r) or_return
		t := time.tick_now()
		for shown && time.tick_since(t) < KEYBOARD_HIDE_WAIT_MS * time.Millisecond {
			time.sleep(KEYBOARD_MOVE_POLL_MS * time.Millisecond)
			now: [4]i32
			shown, now = keyboard_frame(r) or_return
			if now == at do break
			at = now
		}
		return
	}
	w, h := r.w, r.h_px
	if !(keyboard_shown(r) or_return) do return nil
	if ios_flutter(r, r.ios_app) {
		for &n in r.h.nodes do if n.kept && has_bounds(n) && n.id == "Done" && n.parent >= 0 {
			in_keyboard := false
			for p := n.parent; p >= 0 && !in_keyboard; p = r.h.nodes[p].parent do in_keyboard = r.h.nodes[p].class == "Keyboard"
			if !in_keyboard do continue
			note(r, "a Flutter app: pressing the keyboard's Done key")
			if _, ok := op_press(r.c, n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2, IOS_FRAME_TAP_MS); !ok do return AGENT_LOST
			settle(r) or_return
			break
		}
	} else {
		swipe_points(r, w / 2, h / 2, w / 2, i32(f32(h) * 0.47), 50, nil) or_return
		if !(keyboard_shown(r) or_return) do return nil
		// swipe_points settled already.
		swipe_points(r, w / 2, h / 2, i32(f32(w) * 0.47), h / 2, 50, nil) or_return
	}
	if keyboard_shown(r) or_return {
		if r.debug {
			b := strings.builder_make(context.temp_allocator)
			for &n in r.h.nodes do if n.id != "" && (n.class == "Key" || n.class == "Button") do fmt.sbprintf(&b, " %s(%v)", n.id, n.kept)
			note(r, "the keyboard stayed up; its keys with an id:%s", strings.to_string(b))
		}
		if ios_flutter(r, r.ios_app) {
			return "Couldn't hide the keyboard: its field has no Done key (a multiline field or a number pad has none), and a Flutter app closes the keyboard on nothing else unless it asks to. Tap where the app closes it (outside the field, if it unfocuses on a tap there), or give the field a Done action (textInputAction: TextInputAction.done)."
		}
		return "Couldn't hide the keyboard. This can happen if the app uses a custom input or doesn't expose a standard dismiss action."
	}
	return nil
}

// A sub-flow: its own env scope, the caller's env then its own, then onFlowStart, commands,
// onFlowComplete. It counts as an interaction (the `when:` and lookup timeouts start again)
// when one of its commands did, as in Maestro: a sub-flow whose checks were all false, or
// that only asserted, does not.
@(private = "file")
run_sub :: proc(r: ^Runner, s: Sub_Flow) -> (mutating: bool, err: Err) {
	push_scope(r)
	defer pop_scope(r)
	if e := define_env(r, s.call_env[:]); e != nil do return false, e
	if e := define_env(r, s.env[:]); e != nil do return false, e
	ok := true
	if len(s.on_start) > 0 do ok = run_list(r, s.on_start[:], "s", &mutating)
	if ok do ok = run_list(r, s.commands[:], mutated = &mutating)
	if len(s.on_complete) > 0 do ok = run_list(r, s.on_complete[:], "c", &mutating) && ok
	if !ok do return mutating, SUB_FLOW_FAILED
	return mutating, nil
}

@(private = "file")
tap :: proc(r: ^Runner, c: ^Cmd, d: Tap) -> Err {
	x, y: i32
	// The tapped element as it was (strings copied: the hierarchy's arena is reset by reads).
	tapped: struct {
		text, desc, class: string,
		flags:             Flags,
		path:              u64, // class_path
		window:            map[u64]struct{}, // window_texts
	}
	center: [2]i32 // the element's center when tapped (the tap can land off it: uncovered_point)
	in_sheet := false // iOS: the element is in a system sheet or alert (sheet_retries)
	on_field := false // the element is a text field or holds one (field_of)
	to_focus := false // a text field the tap should focus (the focus check after the tap)
	field_at: [4]i32 // that field's bounds when tapped
	window_before: u64 // Android: what the element's window said (window_content)
	off_keyboard := false // Android: the element is the app's, the keyboard not over it (op_tap)
	if d.sel == nil {
		p := eval(r, d.point) or_return
		ok: bool
		x, y, ok = parse_point(p, r.w, r.h_px)
		if !ok do return fmt.aprintf("invalid point `%s`", p, allocator = r.alloc)
	} else {
		el := find_element(r, d.sel, c.optional, -1) or_return
		// Under a loading overlay (loading_cover), the tap would land on the overlay: wait for
		// it to go (up to the lookup's time; then tap anyway), settle, and find the element
		// again where it rests. speedrun's settle does not wait for a spinner (an endless
		// animation), and an overlay's fade shows nowhere in the hierarchy.
		debug_at(r, el)
		if blocked, listed := under_loading(r, el) or_return; blocked {
			t := time.tick_now()
			// The overlay, for the note (Android's tree names it; read again below).
			what := ""
			if cover := loading_cover(r, el) if r.dev.platform == .Android else -1; cover >= 0 {
				c := r.h.nodes[cover]
				what = fmt.aprintf(" (#%d %s %d,%d-%d,%d)", cover, c.class, c.left, c.top, c.right, c.bottom, allocator = r.alloc)
			}
			limit := time.Duration(adjusted(r, OPTIONAL_LOOKUP_TIMEOUT_MS if c.optional else LOOKUP_TIMEOUT_MS)) * time.Millisecond
			// Nothing listed in the way (no spinner): a cover the tree does not show yet, such as
			// an overlay fading in, which takes touches before iOS lists it; waited for briefly.
			if !listed do limit = min(limit, UNLISTED_COVER_WAIT_MS * time.Millisecond)
			for el >= 0 && time.tick_since(t) < limit {
				// Web: read again once the page changes.
				if r.dev.platform == .Web {
					if _, ok := op_web_change(r.c, i64((limit - time.tick_since(t)) / time.Millisecond)); !ok do return AGENT_LOST
				}
				if !read_screen(r) do return AGENT_LOST
				el = select(r, d.sel) or_return
				if el < 0 do break
				if still, _ := under_loading(r, el) or_return; !still do break
			}
			note(r, "under a loading overlay%s: waited %.0f ms", what, us(t) / 1000)
			settle(r, no_change_ms = 0) or_return
			el = find_element(r, d.sel, c.optional, -1) or_return
		}
		// Android: under another screen (screen_over), one closing that the app has not removed
		// yet, which takes the touches: wait for it to go (up to SCREEN_OVER_WAIT_MS; then tap
		// anyway), settle, and find the element again.
		if over := screen_over(r, el) if r.dev.platform == .Android else -1; over >= 0 {
			o := r.h.nodes[over]
			note(r, "#%d %s under another screen: #%d %s %d,%d-%d,%d", el, r.h.nodes[el].class, over, o.class, o.left, o.top, o.right, o.bottom)
			t := time.tick_now()
			for time.tick_since(t) < SCREEN_OVER_WAIT_MS * time.Millisecond {
				time.sleep(50 * time.Millisecond)
				if !read_screen(r) do return AGENT_LOST
				el = select(r, d.sel) or_return
				if el < 0 || screen_over(r, el) < 0 do break
			}
			note(r, "under another screen: waited %.0f ms", us(t) / 1000)
			settle(r, no_change_ms = 0) or_return
			el = find_element(r, d.sel, c.optional, -1) or_return
		}
		// Disabled (a button that turns on once a form is filled or a request ends): a tap on
		// it does nothing, so wait for it to turn on, as a user would (up to DISABLED_WAIT_MS,
		// within the lookup's time; then tap anyway: a flow can tap a button that stays off, to
		// check that nothing happens). Not when the selector names the state (`enabled: false`).
		if _, named := d.sel.enabled.?; !named && .Enabled not_in r.h.nodes[el].flags {
			t := time.tick_now()
			limit := time.Duration(min(DISABLED_WAIT_MS, adjusted(r, OPTIONAL_LOOKUP_TIMEOUT_MS if c.optional else LOOKUP_TIMEOUT_MS))) * time.Millisecond
			for time.tick_since(t) < limit {
				time.sleep(DISABLED_POLL_MS * time.Millisecond) // iOS reads take the app's main thread
				if !read_screen(r) do return AGENT_LOST
				el = select(r, d.sel) or_return
				if el < 0 || .Enabled in r.h.nodes[el].flags do break
			}
			note(r, "disabled: waited %.0f ms", us(t) / 1000)
			settle(r, no_change_ms = 0) or_return
			el = find_element(r, d.sel, c.optional, -1) or_return
		}
		// Web: the page's settle leaves out animations that move only what they animate (a menu
		// growing in, a drawer sliding in): one moving the element or a container of it is waited
		// for here, and the element found again where it rests.
		if r.dev.platform == .Web {
			t := time.tick_now()
			waited, ok := op_web_steady(r.c, el, STEADY_WAIT_MS)
			if !ok do return AGENT_LOST
			if waited {
				note(r, "moving: waited %.0f ms", us(t) / 1000)
				el = find_element(r, d.sel, c.optional, -1) or_return
			}
		}
		if d.point == "" do el, x, y = uncovered_point(r, d.sel, el, c.optional) or_return
		off_keyboard = r.dev.platform == .Android && d.point == "" && !r.keyboard_redo && !in_keyboard(r, el) &&
			!keyboard_at(r, x, y)
		n := r.h.nodes[el]
		center = {n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2}
		tapped = {strings.clone(n.text, r.alloc), strings.clone(n.desc, r.alloc), strings.clone(n.class, r.alloc), n.flags, class_path(r, el), window_texts(r, el)}
		if r.dev.platform == .Android do window_before = window_content(r, el)
		f := field_of(r, el)
		on_field = f >= 0
		if on_field && r.dev.platform != .Web && .Focused not_in r.h.nodes[f].flags {
			to_focus = true
			field_at = {r.h.nodes[f].left, r.h.nodes[f].top, r.h.nodes[f].right, r.h.nodes[f].bottom}
		}
		if r.dev.platform == .IOS {
			for k := r.h.nodes[el].parent; k >= 0 && !in_sheet; k = r.h.nodes[k].parent {
				in_sheet = r.h.nodes[k].class == "Sheet" || r.h.nodes[k].class == "Alert"
			}
		}
		if d.point != "" {
			p := eval(r, d.point) or_return
			ok: bool
			x, y, ok = relative_point(p, n)
			if !ok do return fmt.aprintf("invalid element-relative point `%s`", p, allocator = r.alloc)
		}
	}
	frame := frame_hold(r, d.sel == nil || in_sheet, tapped.class)
	before := r.h.hash
	windows_before := len(r.h.roots)
	app_before := r.h.app_hash
	content_before := r.h.content
	typing_before := typing(r)
	// The screen was read since the last tap: the checks below share that read (one costs
	// ~180 ms on iOS).
	read_since_tap := false
	retapped := false
	for attempt := 0; attempt < (2 if d.retry else 1); attempt += 1 {
		// iOS: repeated taps (doubleTapOn) as one gesture, else they land ~230 ms apart.
		if r.dev.platform != .Android && d.repeat > 1 && !d.long_press {
			if _, ok := op_taps(r.c, x, y, i32(d.repeat), i32(d.delay_ms)); !ok do return AGENT_LOST
		} else do for i in 0 ..< d.repeat {
			t := time.tick_now()
			if d.long_press {
				res, ok := op_press(r.c, x, y, long_press_ms(r))
				if !ok do return AGENT_LOST
				touch_taken(r, res, x, y) or_return
			} else {
				tap_at(r, x, y, frame, off_keyboard) or_return
				// The keyboard came over the element since the read (a sheet focusing its field
				// as it opened): nothing tapped. Found again, the keyboard hidden first when it
				// covers all of it (uncovered_point), and tapped, once.
				if r.keyboard_came {
					settle(r) or_return
					r.keyboard_redo = true
					e := tap(r, c, d)
					r.keyboard_redo = false
					return e
				}
			}
			if d.repeat > 1 {
				left := f64(d.delay_ms) - us(t) / 1000
				if left > 0 do time.sleep(time.Duration(left * f64(time.Millisecond)))
			}
		}
		tapped_at := time.tick_now()
		res := settle_status(r, d.settle_ms) or_return
		status := res.status
		read_since_tap = false
		// iOS presents a system sheet or alert (another process's view in the app, such as
		// "Save Password?") a while before it takes touches, and in the meantime a tap on its
		// buttons does nothing. Such a button always acts (it dismisses or changes the sheet),
		// so one that left the screen unchanged and is still there is tapped again.
		for retry := 0; in_sheet && status == .No_Change && !d.long_press && retry < SHEET_TAP_RETRIES; retry += 1 {
			if !read_screen(r) do return AGENT_LOST
			el := select(r, d.sel) or_return
			if el < 0 do break
			n := r.h.nodes[el]
			x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
			note(r, "a tap in a sheet changed nothing: tapping again")
			tap_at(r, x, y, frame) or_return
			again := settle_status(r, d.settle_ms) or_return
			status = again.status
		}
		// Android: the first touch in a window that had just come, which changed nothing in it.
		// A system permission dialog ignored it ~150 ms after it came in, the button still there:
		// tapped again a moment later, as iOS sheets above. Not with retryTapIfNoChange: false.
		// Nothing changed: no view
		// reported a click, the window drew no frame, the element's window says the same
		// (window_content), and no window came. Other windows can change all the same: the
		// dialog's transition ends and the app's window under it leaves the list, its events
		// ending the settle (v0.4.10 required no change at all, and never tapped again); the
		// status bar's signal goes from three bars to full. Only the first touch a window ever
		// takes: a press can act later with nothing to show for it (Speedrun Bench's second
		// order popup, 2 s on), and the first tap in the app's window after a modal closed,
		// another window than the last touch's, pressed it twice (v0.4.10 to v0.4.12).
		new_window := r.dev.platform == .Android && r.new_window_touch && d.sel != nil && d.point == ""
		taken := res.clicked || res.frames > 0
		for retry := 0; new_window && !taken && !d.long_press && d.repeat == 1 && !d.once && retry < NEW_WINDOW_TAP_RETRIES; retry += 1 {
			time.sleep(NEW_WINDOW_TAP_PAUSE_MS * time.Millisecond)
			if !read_screen(r) do return AGENT_LOST
			el := select(r, d.sel) or_return
			if el < 0 || window_content(r, el) != window_before || len(r.h.roots) > windows_before do break // gone, or the tap acted after all
			n := r.h.nodes[el]
			x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
			note(r, "the first tap in a new window changed nothing: tapping again")
			tap_at(r, x, y, frame) or_return
			again := settle_status(r, d.settle_ms) or_return
			status = again.status
			taken = again.clicked || again.frames > 0
		}
		// Android: React Native runs a press on its JavaScript thread, and a busy one (a screen
		// that just came in, still rendering) runs it later, the main thread idle meanwhile.
		// Anything drawn right after the tap then ended the settle before the press ran, and the
		// next tap landed on the screen the press was about to change (Journey on CI: a second
		// Back, on the closing screen, went nowhere; a tab, on a closing modal). So a tap after
		// which the screen holds the same elements saying the same (where they are left out: a
		// ticker moves on every read) waits for a change until SETTLE_NO_CHANGE_MS after it, as
		// a tap that drew nothing does. A field the tap focuses needs no JavaScript: left out
		// (the focus check below sees to it).
		if r.dev.platform == .Android && status == .Settled && d.repeat == 1 && !d.long_press && !on_field {
			if !read_screen(r) do return AGENT_LOST
			read_since_tap = true
			if r.h.content == content_before {
				note(r, "the tap changed nothing yet: waiting for the app")
				for r.h.content == content_before && time.duration_milliseconds(time.tick_since(tapped_at)) < SETTLE_NO_CHANGE_MS {
					time.sleep(30 * time.Millisecond)
					if !read_screen(r) do return AGENT_LOST
				}
				if r.h.content != content_before {
					note(r, "the screen changed %.0f ms after the tap", time.duration_milliseconds(time.tick_since(tapped_at)))
					settle(r, d.settle_ms, no_change_ms = 0) or_return
					read_since_tap = false
				}
			}
		}
		// The element moved between the lookup and the tap: an app that keeps laying out after
		// it looked settled (Settings inserts a banner ~0.5 s after launch). If it is still
		// there, unchanged (nothing reacted to the tap: a toggled switch would differ), in the
		// same containers, on the same screen with every text of its window still there, the
		// tap missed it: tap it where it is now. Once. A text gone means the app reacted (a
		// keypad's fourth digit replaced the title and pushed the keys down with an error:
		// tapping again typed a fifth). The screen a tap opened can repeat the tapped text
		// elsewhere: iOS titles a pushed screen with the row that opened it. Only when nothing
		// changed after the tap: a move that came with the tap's own changes is the tap's doing
		// (a "Show more" toggle that the text it opens pushes down: a second tap closed it,
		// issue #9). A flow that says retryTapIfNoChange: false gets one tap, always.
		if d.sel != nil && d.point == "" && d.repeat == 1 && !d.long_press && attempt == 0 && !d.once && status == .No_Change {
			if !read_since_tap && !read_screen(r) do return AGENT_LOST
			read_since_tap = true
			if el := select(r, d.sel) or_return; el >= 0 {
				n := r.h.nodes[el]
				nx, ny := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
				same := n.text == tapped.text && n.desc == tapped.desc && n.flags == tapped.flags
				moved := abs(int(nx - center.x)) > 4 || abs(int(ny - center.y)) > 4
				if same && moved {
					containers := class_path(r, el) == tapped.path
					window := window_texts(r, el)
					shared := 0
					for t in tapped.window do if t in window do shared += 1
					same = containers && shared == len(tapped.window)
					note(r, "tapped %s moved by %d,%d; same containers %v, %d of %d texts still there", tapped.class, nx - center.x, ny - center.y, containers, shared, len(tapped.window))
				}
				// A field the tap focused moves out of the keyboard's way (and the read can
				// predate its focus flag): that is no miss.
				if same && moved && (typing_before || !typing(r)) {
					x, y = nx + x - center.x, ny + y - center.y
					tap_at(r, x, y, frame) or_return
					settle(r, d.settle_ms) or_return
					read_since_tap = false
					retapped = true
				}
			}
		}
		// A tap on a text field (or on an element around one: a test tag on its wrapper) gives
		// it the focus, and inputText types where the focus is. A tap after which the screen is
		// exactly as it was, the field still unfocused (another field keeping the focus: issue
		// #8), was lost: tap again at the same point, once. Not after any change (a field that
		// opens a picker takes no focus). Android asks the agent where the focus is (~2 ms) and
		// reads the screen only when it is not where the field was (a field can also move out
		// of the keyboard's way); iOS reads only after a settle that saw no change, or a read
		// that did not either (its reads take longer).
		if to_focus && !retapped && d.point == "" && d.repeat == 1 && !d.long_press && attempt == 0 && !d.once {
			check := status == .No_Change || (read_since_tap && r.h.content == content_before)
			if r.dev.platform == .Android {
				found, at, ok := op_focus(r.c)
				if !ok do return AGENT_LOST
				check = !found || at[0] >= field_at[2] || at[2] <= field_at[0] || at[1] >= field_at[3] || at[3] <= field_at[1]
				if check do note(r, "the input focus is not where the tapped field was (%s)", fmt.tprintf("at %d,%d-%d,%d", at[0], at[1], at[2], at[3]) if found else "nowhere")
			}
			if check {
				if !read_since_tap && !read_screen(r) do return AGENT_LOST
				read_since_tap = true
				el := select(r, d.sel) or_return
				f := field_of(r, el) if el >= 0 else -1
				// The keyboard's window left out: with a software GPU it redrew after the tap.
				if f >= 0 && .Focused not_in r.h.nodes[f].flags && r.h.app_hash == app_before {
					note(r, "the tap left the text field unfocused and the screen as it was: tapping it again")
					tap_at(r, x, y, frame) or_return
					settle(r, d.settle_ms) or_return
					read_since_tap = false
				}
			}
		}
		if !d.retry do break
		if !read_since_tap {
			if !read_screen(r) do return AGENT_LOST
			read_since_tap = true
		}
		if r.h.hash != before do break
	}
	// waitUntilVisible: the screen did not change and something covers the
	// element at its center: wait for it to show (10 reads, 1 s apart), then tap it again.
	if d.sel != nil && d.sel.wait_until_visible {
		if !read_since_tap && !read_screen(r) do return AGENT_LOST
		if r.h.hash != before do return nil
		for attempt in 0 ..< 10 {
			if el := select(r, d.sel) or_return; el >= 0 {
				n := r.h.nodes[el]
				x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
				if element_at(r, r.h.roots[:], x, y) == el do break
			}
			if attempt == 9 do break
			time.sleep(time.Second)
			if !read_screen(r) do return AGENT_LOST
		}
		tap_at(r, x, y, frame) or_return
		settle(r, d.settle_ms) or_return
	}
	return nil
}

// iOS holds a tap 10 ms (the agent's TAP): within a display frame, so no scroll event comes
// between its touch's start and end. React Native gives a touch to the scroll view around it
// when one does, even from a nested one (a carousel paging itself), and cancels the press:
// held 20 ms, 1 tap in 30 on Speedrun Bench's + and − beside such a carousel was lost, and on
// CI's slower simulator the journey failed on one; held 10 ms, none in 576. UIKit's controls
// need the touch to span a frame (a UISwitch toggles from 17 ms): a switch, toggle or
// checkbox, the element types speedrun does not name (sliders, steppers, segmented controls),
// a system sheet's or alert's button, and a tap at a point (its target unknown) are held
// IOS_FRAME_TAP_MS.
IOS_FRAME_TAP_MS :: 20

@(private = "file")
frame_hold :: proc(r: ^Runner, unknown: bool, class: string) -> bool {
	if r.dev.platform != .IOS do return false
	if unknown do return true
	switch class {
	case "Switch", "Toggle", "CheckBox": return true
	}
	return strings.has_prefix(class, "ElementType")
}

@(private = "file")
tap_at :: proc(r: ^Runner, x, y: i32, frame: bool, off_keyboard := false) -> Err {
	note(r, "tap at %d,%d%s", x, y, fmt.tprintf(" (held %d ms)", IOS_FRAME_TAP_MS) if frame else "")
	res: Action_Result
	ok: bool
	if frame {
		res, ok = op_press(r.c, x, y, IOS_FRAME_TAP_MS)
	} else {
		res, ok = op_tap(r.c, x, y, off_keyboard)
	}
	if !ok do return AGENT_LOST
	return touch_taken(r, res, x, y)
}

// Android: a window that is opening, and the one it covers, take no touches until its
// transition ends (issue #9: an Activity's Button tapped during its open transition did
// nothing). The agent waits for transitions before a touch in a new window, and puts a finger
// down the system dropped down again until it takes one, for up to 2 s. A touch it never took
// fails the command: the app never saw it.
touch_taken :: proc(r: ^Runner, res: Action_Result, x, y: i32) -> Err {
	r.new_window_touch = res.window_came
	r.keyboard_came = res.keyboard
	if res.transition_us > 0 do note(r, "a new window: waited %.0f ms for window transitions", f64(res.transition_us) / 1000)
	if res.keyboard do note(r, "the keyboard came over %d,%d since the screen was read: not tapped", x, y)
	if res.dropped == 0 do return nil
	ms := f64(res.dropped_us) / 1000
	if res.untaken do return fmt.aprintf("The touch at %d,%d never reached the app: for %.1f s the system dropped it, no window taking touches there (a window still opening, or the screen off)", x, y, ms / 1000, allocator = r.alloc)
	note(r, "the system dropped %d touch%s at %d,%d, no window taking touches there (one opening): taken after %.0f ms", res.dropped, "" if res.dropped == 1 else "es", x, y, ms)
	return nil
}

// The classes of node `el` and its ancestors, hashed.
@(private = "file")
class_path :: proc(r: ^Runner, el: int) -> u64 {
	h: u64 = 14695981039346656037
	for k := el; k >= 0; k = r.h.nodes[k].parent {
		for c in transmute([]u8)r.h.nodes[k].class do h = (h ~ u64(c)) * 1099511628211
		h = (h ~ u64('/')) * 1099511628211
	}
	return h
}

// The texts and descriptions in the window holding node `el` (its root), hashed, in the
// temp allocator.
@(private = "file")
window_texts :: proc(r: ^Runner, el: int) -> map[u64]struct{} {
	root := el
	for r.h.nodes[root].parent >= 0 do root = r.h.nodes[root].parent
	set := make(map[u64]struct{}, context.temp_allocator)
	for k in subtree(r, root) {
		for s in ([]string{r.h.nodes[k].text, r.h.nodes[k].desc}) do if s != "" {
			h: u64 = 14695981039346656037
			for c in transmute([]u8)s do h = (h ~ u64(c)) * 1099511628211
			set[h] = {}
		}
	}
	return set
}

// What the window holding node `el` says: its nodes' classes, texts, descriptions, ids and
// states, not where they are (a window still moving in reads the same).
@(private = "file")
window_content :: proc(r: ^Runner, el: int) -> u64 {
	root, end := 0, len(r.h.nodes)
	for k in r.h.roots {
		if k > el {
			end = k
			break
		}
		root = k
	}
	h: u64 = 14695981039346656037
	for k in root ..< end {
		n := r.h.nodes[k]
		for s in ([]string{n.class, n.text, n.desc, n.id}) {
			for c in transmute([]u8)s do h = (h ~ u64(c)) * 1099511628211
			h = (h ~ 0xff) * 1099511628211
		}
		h = (h ~ u64(transmute(u8)(n.flags - {.Restless}))) * 1099511628211
	}
	return h
}

// A text field on Android or iOS: what inputText types into once it has the focus.
@(private = "file")
text_field :: proc(n: H_Node) -> bool {
	switch n.class {
	case "TextField", "SecureTextField", "TextView", "SearchField": return true
	}
	return strings.has_suffix(n.class, "EditText")
}

// The text field node `el` is, or the only one shown inside it (a test tag on a field's
// wrapper); -1 when none, or several.
@(private = "file")
field_of :: proc(r: ^Runner, el: int) -> int {
	if text_field(r.h.nodes[el]) do return el
	found := -1
	for k in subtree(r, el) do if k != el && r.h.nodes[k].kept && text_field(r.h.nodes[k]) {
		if found >= 0 do return -1
		found = k
	}
	return found
}

// A keyboard is up or a text field has the focus, in the last read.
@(private = "file")
typing :: proc(r: ^Runner) -> bool {
	for &n in r.h.nodes {
		if !n.kept do continue
		if n.class == "Keyboard" do return true // iOS
		if .Focused in n.flags && (strings.has_suffix(n.class, "EditText") || n.class == "TextField" ||
			n.class == "SecureTextField" || n.class == "TextView" || n.class == "SearchField" ||
			n.class == "input" || n.class == "textarea") {
			return true
		}
	}
	return false
}

// Something else is on top at the element's center: a sticky footer or header over a list,
// a node drawn after the element (later in the tree, outside its own subtree) that contains
// the point. Containers as large as half the screen do not count: a transparent overlay
// spanning the screen would hide everything.
@(private = "file")
covered_by :: proc(r: ^Runner, el: int) -> int {
	n := r.h.nodes[el]
	return cover_at(r, el, n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2)
}

// Android: another screen over the element, as a closing screen lies over the one under it
// until the app removes it (React Navigation's JavaScript stack keeps it mounted, taking the
// touches, issues #19 and #20): something at the element's center that is not one of its
// containers, in a screen-sized container that is not one of them either, with the bounds of
// the element's own screen-sized container, and drawn over it: where the two containers'
// branches part, the other's has the higher drawing order (the tree's order says nothing:
// Android lists siblings by their place on screen). A see-through layer over the whole window
// (a portal's host) holds nothing at the point; a sticky footer is in the element's own screen;
// the keyboard and a dialog are other windows. -1: none.
@(private = "file")
screen_over :: proc(r: ^Runner, el: int) -> int {
	half := i64(r.w) * i64(r.h_px) / 2
	big :: proc(n: H_Node, half: i64) -> bool {return i64(n.right - n.left) * i64(n.bottom - n.top) >= half}
	holds :: proc(r: ^Runner, p, k: int) -> bool {
		for q := r.h.nodes[k].parent; q >= 0; q = r.h.nodes[q].parent do if q == p do return true
		return false
	}
	screen_of :: proc(r: ^Runner, k: int, half: i64) -> int {
		for p := r.h.nodes[k].parent; p >= 0; p = r.h.nodes[p].parent do if big(r.h.nodes[p], half) do return p
		return -1
	}
	own := screen_of(r, el, half)
	if own < 0 do return -1
	n, b := r.h.nodes[el], r.h.nodes[own]
	x, y := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
	end := el + 1
	for end < len(r.h.nodes) && r.h.nodes[end].depth > n.depth do end += 1
	for c, k in r.h.nodes {
		if (k >= el && k < end) || !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
		if big(c, half) || holds(r, k, el) do continue
		other := screen_of(r, k, half)
		if other < 0 || other == own || holds(r, other, el) do continue
		a := r.h.nodes[other]
		if abs(int(a.left - b.left)) > 8 || abs(int(a.top - b.top)) > 8 || abs(int(a.right - b.right)) > 8 || abs(int(a.bottom - b.bottom)) > 8 do continue
		if drawn_over(r, other, own) do return other
	}
	return -1
}

// Node `a` is drawn over node `b` (Android): of their branches where they part, a's has the
// higher drawing order. False in different windows, or when one holds the other.
@(private = "file")
drawn_over :: proc(r: ^Runner, a, b: int) -> bool {
	path :: proc(r: ^Runner, k: int) -> [dynamic]int {
		p: [dynamic]int
		p.allocator = context.temp_allocator
		for q := k; q >= 0; q = r.h.nodes[q].parent do inject_at(&p, 0, q)
		return p
	}
	pa, pb := path(r, a), path(r, b)
	i := 0
	for i < len(pa) && i < len(pb) && pa[i] == pb[i] do i += 1
	if i == 0 || i >= len(pa) || i >= len(pb) do return false
	return r.h.nodes[pa[i]].drawing > r.h.nodes[pb[i]].drawing
}

// A spinner or a progress bar: iOS's activity and progress indicators, Android's ProgressBar.
@(private = "file")
busy_indicator :: proc(n: H_Node) -> bool {
	switch n.class {
	case "ActivityIndicator", "ProgressIndicator": return true
	}
	return strings.has_suffix(n.class, "ProgressBar")
}

// A loading overlay over the element, in Android's tree (iOS asks its hit test, see
// under_loading): a node over the element's center, outside it and not one of its containers,
// that is a spinner or holds one: a branch laid over the element. Apps draw one over a screen
// while it loads, often see-through and fading in: the element shows through and stays in the
// hierarchy, but the overlay takes the touches. The tree's order says nothing (Android orders
// siblings by their place on screen, not as drawn: an overlay from a screen's top edge comes
// before content below a padding), but its parents are the views' own. A spinner shows at its
// own size, whatever its container's. A spinner in a list (a scrollable node from the
// candidate down) is a row's, not an overlay's: Compose reports a list under inset tabs at its
// whole frame (the bounding box of what the tabs leave uncovered), and a tap on a tab over a
// list of running tasks waited 17 s for the "overlay" to go (Compose Bench's Tasks). A list
// whose rows all show is not scrollable: what the element is drawn over (drawn_over) is no
// overlay either (the same screen on API 37's taller one, the 12 rows fitting, waited 17 s
// again). -1: none.
@(private = "file")
loading_cover :: proc(r: ^Runner, el: int) -> int {
	n := r.h.nodes[el]
	x, y := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
	end := el + 1
	for end < len(r.h.nodes) && r.h.nodes[end].depth > n.depth do end += 1
	outer: for c, k in r.h.nodes {
		if (k >= el && k < end) || !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
		if drawn_over(r, el, k) do continue
		if busy_indicator(c) do return k
		for p := n.parent; p >= 0; p = r.h.nodes[p].parent do if p == k do continue outer
		for j := k + 1; j < len(r.h.nodes) && r.h.nodes[j].depth > c.depth; j += 1 {
			if r.h.nodes[j].kept && busy_indicator(r.h.nodes[j]) && !in_list(r, j, k) do return k
		}
	}
	return -1
}

// Whether node `j` is in a list, at node `top` or below it: a scrollable node on its way up.
@(private = "file")
in_list :: proc(r: ^Runner, j, top: int) -> bool {
	for p := r.h.nodes[j].parent; p >= 0; p = r.h.nodes[p].parent {
		if .Scrollable in r.h.nodes[p].flags do return true
		if p == top do break
	}
	return false
}

// Whether a loading overlay would take a tap on the element (see loading_cover). iOS orders its
// tree by place on screen, not as drawn, and reports a spinner at its own size whatever its
// view's: there the agent asks what a touch at the element's center reaches (the accessibility
// hit test, as XCTest's isHittable: it follows UIKit's touch routing, so a view from 1% opacity
// up counts), and something else takes the tap when it does not reach the element (reaches).
// Asked before every tap: an overlay fading in takes touches before the tree lists it, spinner
// and all. listed: a spinner shows (without one, the wait is short: UNLISTED_COVER_WAIT_MS).
// Android's tree keeps the views' parents (loading_cover).
@(private = "file")
under_loading :: proc(r: ^Runner, el: int) -> (blocked, listed: bool, err: Err) {
	if r.dev.platform == .Android do return loading_cover(r, el) >= 0, true, nil
	n := r.h.nodes[el]
	end := el + 1
	for end < len(r.h.nodes) && r.h.nodes[end].depth > n.depth do end += 1
	spinner := false
	for s, k in r.h.nodes do if s.kept && busy_indicator(s) && (k < el || k >= end) {
		spinner = true
		break
	}
	hit, frame, ok := op_hit(r.c, n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2)
	if !ok do return false, false, AGENT_LOST
	h := r.h.nodes[hit] if hit >= 0 && hit < len(r.h.nodes) else H_Node{class = "(not listed)", left = frame[0], top = frame[1], right = frame[2], bottom = frame[3]}
	note(r, "%s; a touch at the element reaches #%d %s %d,%d-%d,%d (the element: #%d)", "a spinner shows" if spinner else "no spinner listed", hit, h.class, h.left, h.top, h.right, h.bottom, el)
	// Web: the browser's hit test is the page's own (it skips what pointer-events: none leaves
	// out, a button's ripple over its label). What it reaches instead of the element is a cover
	// uncovered_point taps around (a sticky header, a toast) when the read lists it and it is
	// smaller than half the window; else an overlay (a dialog fading out, a loading veil),
	// waited for.
	if r.dev.platform == .Web {
		if reaches(r, el, hit, frame) do return false, spinner, nil
		listed_cover := hit >= 0 && hit < len(r.h.nodes) && r.h.nodes[hit].kept &&
			2 * i64(h.right - h.left) * i64(h.bottom - h.top) < i64(r.w) * i64(r.h_px)
		return !listed_cover, spinner, nil
	}
	// Without a spinner, something the tree lists over the element (a toast, a sticky
	// header) is left to uncovered_point, which taps the part that shows: only a cover the
	// tree does not show is waited for.
	if !spinner && covered_by(r, el) >= 0 do return false, false, nil
	return !reaches(r, el, hit, frame), spinner, nil
}

// Android: whether node `k`, outside element `el`'s subtree, is part of it all the same: within
// its frame, in its window, and in every list it is in. Android's accessibility tree can list a
// view's children after it rather than under it: a React Native footer's button came after the
// footer, was taken for a cover, and the tap went to the footer's padding (issue #21). What
// covers an element is outside it: a sticky footer over a row is outside the row's list (if
// within the row's frame, cut at the list's edge), the keyboard and a dialog in other windows.
// iOS and the web have a hit test, which judges a node within the element's frame the same way
// (reaches).
@(private = "file")
part_of :: proc(r: ^Runner, k, el: int) -> bool {
	c, e := r.h.nodes[k], r.h.nodes[el]
	if c.left < e.left - 1 || c.top < e.top - 1 || c.right > e.right + 1 || c.bottom > e.bottom + 1 do return false
	in_it :: proc(r: ^Runner, k, a: int) -> bool {
		for p := r.h.nodes[k].parent; p >= 0; p = r.h.nodes[p].parent do if p == a do return true
		return false
	}
	root := el
	for r.h.nodes[root].parent >= 0 do root = r.h.nodes[root].parent
	if !in_it(r, k, root) do return false
	for a := e.parent; a >= 0; a = r.h.nodes[a].parent {
		if scroll_container(r.h.nodes[a]) && !in_it(r, k, a) do return false
	}
	return true
}

// Whether a touch the hit test took to node `hit` reaches element `el`: the element, a node in
// it, one of its containers, or a node within its frame (React Native lists a button twice on
// iOS, siblings with one frame: the hit test may answer the other). A hit the last read does
// not list (-1) is judged by the frame of what it reaches (`frame`): within the element's, a
// part of it the tree leaves out (a React Native button's text); anything else, a view drawn
// over it since the read, such as an overlay fading in, which takes touches before the tree
// lists it. Unknown (no frame, or a node past the last read's) counts as the element: nothing
// is known to be in the way.
@(private = "file")
reaches :: proc(r: ^Runner, el, hit: int, frame: [4]i32) -> bool {
	e := r.h.nodes[el]
	within :: proc(f: [4]i32, e: H_Node) -> bool {
		// a point of slack: frames are rounded
		return f[0] >= e.left - 1 && f[1] >= e.top - 1 && f[2] <= e.right + 1 && f[3] <= e.bottom + 1
	}
	if hit < 0 do return frame == {} || within(frame, e)
	if hit >= len(r.h.nodes) do return true
	end := el + 1
	for end < len(r.h.nodes) && r.h.nodes[end].depth > e.depth do end += 1
	if hit >= el && hit < end do return true
	for p := e.parent; p >= 0; p = r.h.nodes[p].parent do if p == hit do return true
	h := r.h.nodes[hit]
	return within({h.left, h.top, h.right, h.bottom}, e)
}

// What would take a tap at the element's center in its place (covered_by's rules): a sticky
// footer or header, the keyboard. iOS's tree is ordered by place on screen, not as drawn: its
// hit test has the last word there. -1: none.
@(private = "file")
tap_cover :: proc(r: ^Runner, el: int) -> (int, Err) {
	cover := covered_by(r, el)
	if cover < 0 || r.dev.platform == .Android do return cover, nil
	n := r.h.nodes[el]
	hit, frame, ok := op_hit(r.c, n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2)
	if !ok do return -1, AGENT_LOST
	if reaches(r, el, hit, frame) do return -1, nil
	return cover, nil
}

// Where to tap element `el` (found by `sel`): its center, unless something fixed covers it
// there (tap_cover), which would take the tap. As a user would, an element in a list that
// scrolls the cover's way is dragged just clear (clear_of; up to MAX_COVER_CLEARS drags, while
// it moves) and found again. One still covered (no such list: the keyboard over a screen that
// does not scroll) is tapped in the middle of the largest part of it that shows, if that part
// is no sliver. On Android, one the keyboard hides all of (a dialog's button under it, the
// dialog's field focused) is tapped once the keyboard is hidden, as hideKeyboard does it:
// at its center, the tap landed on the keyboard (a team's CI: Gboard's clipboard opened, the
// dialog stayed). Else at its center, as before. idx: the element as found last.
@(private = "file")
uncovered_point :: proc(r: ^Runner, sel: ^Selector, el: int, optional: bool) -> (idx: int, x, y: i32, err: Err) {
	idx = el
	n := r.h.nodes[idx]
	x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
	cover := tap_cover(r, idx) or_return
	if cover < 0 do return
	gain := 1.0 // the content's move for the finger's, on the last drag
	for clears := 0; clears < MAX_COVER_CLEARS; clears += 1 {
		n = r.h.nodes[idx]
		c := r.h.nodes[cover]
		// A bar along the top or bottom is cleared up or down, one along a side sideways: by
		// the nearest list around the element that scrolls that way, unless the cover is in it
		// too (it moves along).
		vertical := c.right - c.left >= c.bottom - c.top
		sv := -1
		for p := n.parent; p >= 0 && sv < 0; p = r.h.nodes[p].parent {
			if r.h.nodes[p].kept && scroll_container(r.h.nodes[p]) && scrolls_sideways(r, p) != vertical do sv = p
		}
		if sv < 0 do break
		end := sv + 1
		for end < len(r.h.nodes) && r.h.nodes[end].depth > r.h.nodes[sv].depth do end += 1
		if cover > sv && cover < end do break
		// The drag: in the part of the list that shows, clear of the cover, from its middle
		// over up to half its length.
		s := r.h.nodes[sv]
		lo, hi, cover_lo, cover_hi, screen := max(s.top, 0), min(s.bottom, r.h_px), c.top, c.bottom, r.h_px
		if !vertical do lo, hi, cover_lo, cover_hi, screen = max(s.left, 0), min(s.right, r.w), c.left, c.right, r.w
		if cover_lo + (cover_hi - cover_lo) / 2 > screen / 2 {
			hi = min(hi, cover_lo)
		} else {
			lo = max(lo, cover_hi)
		}
		if hi - lo < r.w / 6 do break
		mid := lo + (hi - lo) / 2
		cx, cy, ex, ey: i32
		if vertical {
			cx = clamp(s.left + (s.right - s.left) / 2, 0, r.w - 1)
			cy, ex, ey = mid, cx, lo
		} else {
			cy = clamp(s.top + (s.bottom - s.top) / 2, 0, r.h_px - 1)
			cx, ex, ey = mid, lo, cy
		}
		// A list can move less than the finger (half of a short drag on the product page, on
		// Android): a drag after one that fell short goes as much farther.
		tx, ty := clear_of(r, idx, cover, cx, cy, ex, ey)
		if vertical {
			ty = cy + clamp(i32(f64(ty - cy) / gain), lo - cy, hi - cy)
		} else {
			tx = cx + clamp(i32(f64(tx - cx) / gain), lo - cx, hi - cx)
		}
		note(r, "%s covered by %s: drag %d,%d -> %d,%d", n.class, c.class, cx, cy, tx, ty)
		frame := [4]i32{n.left, n.top, n.right, n.bottom}
		if _, ok := op_swipe(r.c, cx, cy, tx, ty, SCROLL_DRAG_MS, cancel = vertical); !ok do return idx, x, y, AGENT_LOST
		// Android injects the drag at once, stamped as if it had just ended (see scroll_until).
		if r.dev.platform == .Android do time.sleep(time.Duration(SCROLL_DRAG_MS + 60 + 20) * time.Millisecond)
		settle(r, no_change_ms = 500) or_return
		idx = find_element(r, sel, optional, -1) or_return
		n = r.h.nodes[idx]
		x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
		note(r, "%s now at %d,%d-%d,%d", n.class, n.left, n.top, n.right, n.bottom)
		cover = tap_cover(r, idx) or_return
		if cover < 0 do return
		if frame == {n.left, n.top, n.right, n.bottom} do break // the list moves no further
		// How far it moved, by its edge on the side it moved to (the other can be cut by the
		// screen's edge).
		asked, moved := ty - cy, (n.top - frame[1] if ty < cy else n.bottom - frame[3])
		if !vertical do asked, moved = tx - cx, (n.left - frame[0] if tx < cx else n.right - frame[2])
		if asked != 0 && moved * asked > 0 do gain = clamp(f64(moved) / f64(asked), 0.2, 1)
	}
	p, shows := part_shown(r, idx, cover)
	if !shows && r.dev.platform == .Android && in_keyboard(r, cover) {
		note(r, "%s under the keyboard: hiding it first", r.h.nodes[idx].class)
		if gone := android_hide_keyboard(r) or_return; !gone do note(r, "the keyboard stayed up")
		idx = find_element(r, sel, optional, -1) or_return
		n = r.h.nodes[idx]
		x, y = n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
		cover = tap_cover(r, idx) or_return
		if cover < 0 do return
		p, shows = part_shown(r, idx, cover)
	}
	if !shows do return
	n = r.h.nodes[idx]
	px, py := p[0] + (p[2] - p[0]) / 2, p[1] + (p[3] - p[1]) / 2
	if cover_at(r, idx, px, py) >= 0 do return
	note(r, "%s covered by %s: tapping its part that shows, at %d,%d", n.class, r.h.nodes[cover].class, px, py)
	return idx, px, py, nil
}

// The largest part of element `el` that `cover` leaves showing (above, below, left or right
// of it), if it is no sliver.
@(private = "file")
part_shown :: proc(r: ^Runner, el, cover: int) -> (part: [4]i32, ok: bool) {
	n, c := r.h.nodes[el], r.h.nodes[cover]
	parts := [4][4]i32 {
		{n.left, n.top, n.right, min(n.bottom, c.top)}, // above the cover
		{n.left, max(n.top, c.bottom), n.right, n.bottom}, // below
		{n.left, n.top, min(n.right, c.left), n.bottom}, // left of it
		{max(n.left, c.right), n.top, n.right, n.bottom}, // right of it
	}
	least := max(r.w / 60, 4)
	area := i64(0)
	for p in parts {
		w, h := p[2] - p[0], p[3] - p[1]
		if w < least || h < least || i64(w) * i64(h) <= area do continue
		part, ok, area = p, true, i64(w) * i64(h)
	}
	return
}

// Android: node `k` is in the keyboard's window, the one holding the input method's input
// area (android:id/inputArea), whatever the keyboard app.
in_keyboard :: proc(r: ^Runner, k: int) -> bool {
	for root, i in r.h.roots {
		end := r.h.roots[i + 1] if i + 1 < len(r.h.roots) else len(r.h.nodes)
		if k >= root && k < end do return keyboard_window(r, root, end)
	}
	return false
}

// Android: the keyboard is at x, y: a node of its window holds the point, one smaller than half
// the screen (cover_at's rule: the window's own containers span it).
@(private = "file")
keyboard_at :: proc(r: ^Runner, x, y: i32) -> bool {
	for root, i in r.h.roots {
		end := r.h.roots[i + 1] if i + 1 < len(r.h.roots) else len(r.h.nodes)
		if !keyboard_window(r, root, end) do continue
		for k in root ..< end {
			c := r.h.nodes[k]
			if !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
			if 2 * i64(c.right - c.left) * i64(c.bottom - c.top) < i64(r.w) * i64(r.h_px) do return true
		}
	}
	return false
}

@(private = "file")
keyboard_window :: proc(r: ^Runner, root, end: int) -> bool {
	for k in root ..< end do if r.h.nodes[k].id == "android:id/inputArea" do return true
	return false
}

// What the screen holds at the element's center, in tree order, the window-wide containers
// left out: what a tap there may hit (note).
@(private = "file")
debug_at :: proc(r: ^Runner, el: int) {
	n := r.h.nodes[el]
	x, y := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "at %d,%d:", x, y)
	shown := 0
	for c, k in r.h.nodes {
		if !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
		if c.left <= 0 && c.top <= 0 && c.right >= r.w && c.bottom >= r.h_px do continue
		label := c.text if c.text != "" else c.desc
		fmt.sbprintf(&b, " %s#%d %s%s%s%s %d,%d-%d,%d;", "*" if k == el else "", k, c.class, " id=" if c.id != "" else "", c.id,
			fmt.tprintf(" %q", label) if label != "" else "", c.left, c.top, c.right, c.bottom)
		shown += 1
		if shown == 12 do break
	}
	note(r, "%s", strings.to_string(b))
}

// What would cover the element at a point of the screen (covered_by's rules).
@(private = "file")
cover_at :: proc(r: ^Runner, el: int, x, y: i32) -> int {
	n := r.h.nodes[el]
	k := el + 1
	for k < len(r.h.nodes) && r.h.nodes[k].depth > n.depth do k += 1 // its own subtree
	nodes: for ; k < len(r.h.nodes); k += 1 {
		c := r.h.nodes[k]
		if !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
		if scroll_indicator(r, c) do continue
		if r.dev.platform == .Android && part_of(r, k, el) do continue
		// Content of another list is no fixed chrome (a closed drawer's menu, which
		// accessibility still places on screen): only views outside any other scroll view
		// count.
		for a := c.parent; a >= 0; a = r.h.nodes[a].parent {
			if !scroll_container(r.h.nodes[a]) do continue
			holds := false
			for e := r.h.nodes[el].parent; e >= 0 && !holds; e = r.h.nodes[e].parent do holds = e == a
			if !holds do continue nodes
		}
		if 2 * i64(c.right - c.left) * i64(c.bottom - c.top) < i64(r.w) * i64(r.h_px) {
			note(r, "%s covered by #%d %s %d,%d-%d,%d (in #%d; the element #%d in #%d)", n.class, k, c.class,
				c.left, c.top, c.right, c.bottom, c.parent, el, n.parent)
			return k
		}
	}
	// Android orders a list's children by place, not as drawn: its sticky section header
	// comes before the rows it is drawn over. A list holds a content view, which holds a cell
	// per row or header: a cell before the element's own at the point, as wide as it, overlaps
	// it, which rows do not: a header. (A view inside the element's cell, a card's
	// background, is no cover.)
	if r.dev.platform == .Android {
		cell := el
		for cell >= 0 {
			p := r.h.nodes[cell].parent
			if p < 0 || r.h.nodes[p].parent < 0 do break
			if scroll_container(r.h.nodes[r.h.nodes[p].parent]) do break
			cell = p
		}
		content := r.h.nodes[cell].parent if cell >= 0 else -1
		// (A list that scrolls sideways has no sticky headers: its cells may overlap a little.)
		if content >= 0 && r.h.nodes[content].parent >= 0 && scroll_container(r.h.nodes[r.h.nodes[content].parent]) && !scrolls_sideways(r, r.h.nodes[content].parent) {
			for j in r.h.nodes[content].children {
				if j >= cell do break
				c := r.h.nodes[j]
				if !c.kept || x < c.left || x >= c.right || y < c.top || y >= c.bottom do continue
				if c.left > n.left || c.right < n.right do continue
				note(r, "%s covered by %s %d,%d-%d,%d, a cell before it", n.class, c.class, c.left, c.top, c.right, c.bottom)
				return j
			}
		}
	}
	return -1
}

// iOS's scroll indicators are elements over the content they scroll ("Horizontal scroll
// bar, 1 page", value "0%"), with a touch area ~30 points wide: no cover. Known by their
// value, a percentage, under a scroll view.
scroll_indicator :: proc(r: ^Runner, n: H_Node) -> bool {
	if r.dev.platform != .IOS || n.parent < 0 || !scroll_container(r.h.nodes[n.parent]) do return false
	if len(n.text) < 2 || n.text[len(n.text) - 1] != '%' do return false
	_, ok := strconv.parse_int(n.text[:len(n.text) - 1])
	return ok
}

// A scroll view: Android's scrollable flag, iOS's element types.
@(private = "file")
scroll_container :: proc(n: H_Node) -> bool {
	if .Scrollable in n.flags do return true
	switch n.class {
	case "ScrollView", "Table", "CollectionView": return true
	}
	return false
}

// The end of a drag from (cx, cy) that moves the element just clear of its cover, along the
// stride to (ex, ey) or back, with a margin of a twelfth of the screen width (past touch slop,
// short of pulling a list's end much past its bounce). The cover's half of the screen tells
// which way: a bar along the bottom takes content up, one along the top down (an element
// inside a bar's span, the bar's middle is no guide: iOS 26 Settings' toolbar).
@(private = "file")
clear_of :: proc(r: ^Runner, el, cover: int, cx, cy, ex, ey: i32) -> (i32, i32) {
	n, c := r.h.nodes[el], r.h.nodes[cover]
	margin := r.w / 12
	if ey != cy {
		shift := c.bottom - n.top + margin // the cover is above: content down
		if c.top + (c.bottom - c.top) / 2 > r.h_px / 2 do shift = -(n.bottom - c.top + margin)
		stride := i32(abs(int(ey - cy)))
		return cx, cy + clamp(shift, -stride, stride)
	}
	shift := c.right - n.left + margin
	if c.left + (c.right - c.left) / 2 > r.w / 2 do shift = -(n.right - c.left + margin)
	stride := i32(abs(int(ex - cx)))
	return cx + clamp(shift, -stride, stride), cy
}

// The end of a drag from (cx, cy) along the stride to (ex, ey) that brings an element its
// list cuts on the side it comes in from (iOS) all in: a margin past the list's edge, or past
// a bar drawn over that edge (a toolbar). A full stride pulls a list that ends just after the
// element past its end, and the settle waits out the bounce back (0.1-0.4 s). ok = false: no
// such drag (not cut on that side, or as large as half the screen).
@(private = "file")
bring_in :: proc(r: ^Runner, el: int, cx, cy, ex, ey: i32) -> (tx, ty: i32, ok: bool) {
	n := r.h.nodes[el]
	if n.full_area <= 0 do return
	f := n.full
	margin := r.w / 12
	if ey != cy {
		h := f[3] - f[1]
		if 2 * h > r.h_px do return
		x := n.left + (n.right - n.left) / 2
		shift: i32 // content down
		if ey < cy { // content up: in from the bottom
			if f[3] <= n.bottom do return
			shift = -(f[3] - n.bottom + margin)
			if c := cover_at(r, el, x, n.bottom - margin - h / 2); c >= 0 && r.h.nodes[c].top > r.h_px / 2 {
				shift = -(f[3] - r.h.nodes[c].top + margin)
			}
		} else {
			if f[1] >= n.top do return
			shift = n.top - f[1] + margin
			if c := cover_at(r, el, x, n.top + margin + h / 2); c >= 0 && r.h.nodes[c].bottom < r.h_px / 2 {
				shift = r.h.nodes[c].bottom - f[1] + margin
			}
		}
		stride := i32(abs(int(ey - cy)))
		return cx, cy + clamp(shift, -stride, stride), true
	}
	w := f[2] - f[0]
	if 2 * w > r.w do return
	y := n.top + (n.bottom - n.top) / 2
	shift: i32 // content right
	if ex < cx { // content left: in from the right
		if f[2] <= n.right do return
		shift = -(f[2] - n.right + margin)
		if c := cover_at(r, el, n.right - margin - w / 2, y); c >= 0 && r.h.nodes[c].left > r.w / 2 {
			shift = -(f[2] - r.h.nodes[c].left + margin)
		}
	} else {
		if f[0] >= n.left do return
		shift = n.left - f[0] + margin
		if c := cover_at(r, el, n.left + margin + w / 2, y); c >= 0 && r.h.nodes[c].right < r.w / 2 {
			shift = r.h.nodes[c].right - f[0] + margin
		}
	}
	stride := i32(abs(int(ex - cx)))
	return cx + clamp(shift, -stride, stride), cy, true
}

// A drag's start and end: cx, cy, ex, ey.
@(private = "file")
Line :: [4]i32

// Where scrollUntilVisible drags sideways, in the order tried (the next when a drag moves
// nothing): across the list the element is in (iOS keeps an element its list has scrolled
// away in the hierarchy, with its frame), the other lists that scroll sideways, the one under
// the screen's center first, then the screen's center. A drag runs from 90% of the screen's
// width, or a margin inside the list, to 10%: a drag that does not fling moves a list by its
// length, and past half a page a paging list turns the page instead of springing back.
@(private = "file")
side_lines :: proc(r: ^Runner, sel: ^Selector, dir: Swipe_Dir) -> (lines: [8]Line, count: int) {
	add :: proc(lines: ^[8]Line, count: ^int, l: Line) {
		for k in 0 ..< count^ do if lines[k] == l do return
		if count^ < len(lines) {
			lines[count^] = l
			count^ += 1
		}
	}
	across :: proc(r: ^Runner, dir: Swipe_Dir, sv: H_Node, y: i32) -> Line {
		margin := r.w / 12
		y := clamp(y, max(sv.top, 0) + 1, min(sv.bottom, r.h_px) - 1)
		if dir == .Left do return {min(sv.right - margin, r.w * 9 / 10), y, r.w / 10, y}
		return {max(sv.left + margin, r.w / 10), y, r.w * 9 / 10, y}
	}
	if r.dev.platform == .IOS && sel.child_of == nil {
		all := make([]int, len(r.h.nodes), context.temp_allocator)
		for &k, i in all do k = i
		if res, err := apply(r, sel, all); err == nil && len(res) > 0 {
			n := r.h.nodes[res[0]]
			f := n.full if n.full_area > 0 else {n.left, n.top, n.right, n.bottom}
			for p := n.parent; p >= 0; p = r.h.nodes[p].parent {
				sv := r.h.nodes[p]
				if sv.kept && scroll_container(sv) && scrolls_sideways(r, p) {
					add(&lines, &count, across(r, dir, sv, f[1] + (f[3] - f[1]) / 2))
					break
				}
			}
		}
	}
	lists: [dynamic]int
	lists.allocator = context.temp_allocator
	for n, k in r.h.nodes {
		if n.kept && n.right > n.left && n.bottom > n.top && scroll_container(n) && scrolls_sideways(r, k) do append(&lists, k)
	}
	// Nearest to the screen's center first: 0 for the one it is in.
	off_center :: proc(r: ^Runner, n: H_Node) -> i32 {
		cx, cy := r.w / 2, r.h_px / 2
		dx := max(n.left - cx, cx - n.right, 0)
		dy := max(n.top - cy, cy - n.bottom, 0)
		return dx + dy
	}
	for len(lists) > 0 {
		best := 0
		for k in 1 ..< len(lists) do if off_center(r, r.h.nodes[lists[k]]) < off_center(r, r.h.nodes[lists[best]]) do best = k
		sv := r.h.nodes[lists[best]]
		add(&lines, &count, across(r, dir, sv, sv.top + (sv.bottom - sv.top) / 2))
		unordered_remove(&lists, best)
	}
	add(&lines, &count, across(r, dir, H_Node{node = {left = 0, top = 0, right = r.w, bottom = r.h_px}}, r.h_px / 2))
	return
}

// Whether a scroll view scrolls sideways, as far as the hierarchy tells: iOS keeps content
// scrolled away, with its frame, so content past its left or right edge (its own, not a
// nested list's); Android names its horizontal views, else lays out a row of items.
@(private = "file")
scrolls_sideways :: proc(r: ^Runner, sv: int) -> bool {
	n := r.h.nodes[sv]
	if r.dev.platform == .Android {
		if strings.contains(n.class, "HorizontalScrollView") || strings.contains(n.class, "ViewPager") do return true
		if strings.has_suffix(n.class, "ScrollView") || strings.has_suffix(n.class, "ListView") do return false
		// A RecyclerView, Compose's lazy lists: items side by side, not a column or a grid.
		items := n.children[:]
		for len(items) == 1 do items = r.h.nodes[items[0]].children[:]
		if len(items) < 2 do return false
		a := r.h.nodes[items[0]]
		for k in items[1:] {
			b := r.h.nodes[k]
			if b.top >= a.bottom || b.bottom <= a.top do return false
		}
		return true
	}
	f := n.full if n.full_area > 0 else {n.left, n.top, n.right, n.bottom}
	k := sv + 1
	for k < len(r.h.nodes) && r.h.nodes[k].depth > n.depth {
		c := r.h.nodes[k]
		k += 1
		if scroll_container(c) {
			for k < len(r.h.nodes) && r.h.nodes[k].depth > c.depth do k += 1
			continue
		}
		cf := c.full if c.full_area > 0 else {c.left, c.top, c.right, c.bottom}
		if cf[2] > cf[0] && (cf[0] < f[0] - 1 || cf[2] > f[2] + 1) do return true
	}
	return false
}

// The last element containing the point, its own children first.
@(private = "file")
element_at :: proc(r: ^Runner, list: []int, x, y: i32) -> int {
	#reverse for k in list {
		n := r.h.nodes[k]
		if !n.kept do continue
		if e := element_at(r, n.children[:], x, y); e >= 0 do return e
		if has_bounds(n) && x >= n.left && x <= n.right && y >= n.top && y <= n.bottom do return k
	}
	return -1
}

// scrollUntilVisible's drag on Android (iOS's has its own timing). Without a fling, its speed
// does not change how far the content moves.
SCROLL_DRAG_MS :: 50
MAX_COVER_CLEARS :: 2 // scroll_until's drags to clear a cover

// The hold: SPEEDRUN_LONG_PRESS_MS when set (an app with a longer delay of its own), else
// past the longest of the device's delay (Android's setting) and the apps' usual 500 ms.
@(private = "file")
long_press_ms :: proc(r: ^Runner) -> i32 {
	if r.long_press_ms > 0 do return r.long_press_ms
	if v, ok := strconv.parse_int(os.get_env("SPEEDRUN_LONG_PRESS_MS", context.temp_allocator)); ok && v > 0 {
		r.long_press_ms = i32(v)
		return r.long_press_ms
	}
	// Web: pages' long-press handlers wait 400-500 ms (Maestro holds 3 s there).
	if r.dev.platform == .Web {
		r.long_press_ms = LONG_PRESS_APP_MS + 300
		return r.long_press_ms
	}
	delay := i32(LONG_PRESS_APP_MS)
	if r.dev.platform == .Android {
		if v, ok := strconv.parse_int(strings.trim_space(shell(r, "settings get secure long_press_timeout"))); ok {
			delay = max(delay, i32(v))
		}
	}
	r.long_press_ms = delay + LONG_PRESS_MARGIN_MS
	return r.long_press_ms
}

@(private = "file")
scroll_until :: proc(r: ^Runner, c: ^Cmd, d: Scroll_Until) -> Err {
	timeout := parse_timeout(r, d.timeout) or_return
	if timeout < 0 do timeout = 20_000
	speed_s := eval(r, d.speed) or_return
	// `speed` sets a flinging swipe's duration; the drags below do not fling, so only its
	// value is checked.
	if _, sok := strconv.parse_i64(strings.trim_space(speed_s)); !sok {
		return fmt.aprintf("invalid scroll speed `%s`", speed_s, allocator = r.alloc)
	}
	visibility := f64(d.visibility / 100) // integer division: below 100% counts as 0
	dir := swipe_for_scroll(d.direction)
	end := time.tick_now()._nsec + timeout * 1_000_000
	retry_center := 0
	cx, cy := r.w / 2, r.h_px / 2
	ex, ey := edge_point(r, cx, cy, dir)
	// Sideways, where to drag (side_lines), picked before the first drag; the next line when a
	// drag moves nothing.
	sideways := dir == .Left || dir == .Right
	lines: [8]Line
	line, n_lines := 0, 0
	placed := false // up and down: the drag's start placed in the list (below), again after a drag that moved nothing
	// Web: an element the page holds already (off screen, or in a list's hidden part) is
	// scrolled into view at once; the drags below are for one the page has not made yet (a list
	// that renders its rows as they come).
	if r.dev.platform == .Web {
		if !screen_current(r) && !read_screen(r) do return AGENT_LOST
		i := select(r, d.sel) or_return
		if i < 0 || visible_share(r.h.nodes[i], r.w, r.h_px) < max(visibility, 0.1) {
			all := make([]int, len(r.h.nodes), context.temp_allocator)
			for &k, j in all do k = j
			if res := apply(r, d.sel, all) or_return; len(res) > 0 {
				note(r, "in the page off screen: scrolled into view")
				if _, ok := op_web_reveal(r.c, res[0]); !ok do return AGENT_LOST
				settle(r, d.settle_ms, no_change_ms = 0) or_return
			}
		}
	}
	// Each swipe is a drag that does not fling (the agent's SWIPE without the flag): the
	// content stops as the touch lifts. A flinging swipe moves it farther, but it drifts on
	// for 0.5-2 s that a settle would wait out.
	// So the element is looked for right away, without the 500 ms lookups between swipes the
	// flow format specifies: the screen was settled by the previous command, and after a
	// drag it is final once read. A swipe follows as soon as the element is not on screen,
	// and the settle comes once it shows, for the checks below on a still screen.
	// Android's SWIPE injects the drag at once, its events stamped as if it had just ended
	// (the pointer still for 60 ms before lifting): the next one starts after that, as
	// gestures overlapping in time can leave a list stuck. iOS's drag plays out in real time.
	gesture := time.Duration(SCROLL_DRAG_MS + 60 + 20) * time.Millisecond if r.dev.platform == .Android else 0
	moving := false
	swiped: time.Tick
	swiped_from: u64 // what the last drag could move when it began (scroll_signature)
	// The next drag waits for the content to come to rest: two reads in a row with the same
	// signature (last_sig), a list with something in it, for up to 5 more reads or 3 s
	// (unrest, unrest_reads: a slow device's read takes up to 2 s, and a long list re-rendering
	// shows its rows blank, then stale, before they settle). A settle would also wait out
	// iOS's scroll indicator fading (~1 s a drag). One that moved nothing (a list with nothing
	// to scroll yet, its placeholders springing back; its end) waits for the screen to change
	// (stalled: since when).
	last_sig: u64
	unrest, stalled: time.Tick
	unrest_reads := 0
	// Drags made to clear a cover. A real one (a sticky footer) clears in one; one that still
	// covers after two is no cover: views a list shows through (a closed side drawer that
	// accessibility still places on screen), and covers stop counting for this scroll.
	clears := 0
	seen: bool // the last read showed the element partly, at seen_frame
	seen_frame: [4]i32
	for {
		if moving {
			if !read_screen(r) do return AGENT_LOST
			sig, empty := watched(r, cx, cy, !sideways)
			debug_list(r, cx, cy)
			// Android: no wait for rest (see watched).
			still, resting := sig == swiped_from, sig == last_sig && !empty || r.dev.platform != .IOS
			last_sig = sig
			el := select(r, d.sel) or_return
			// Shown as much as asked: a sliver at the screen's edge (an iOS row coming into a
			// list) is dragged on, not settled on and looked at again.
			shown := false
			partly: bool
			frame: [4]i32
			if el >= 0 {
				n := r.h.nodes[el]
				vis := visible_share(n, r.w, r.h_px)
				shown = vis > 0 && vis >= visibility
				partly = vis > 0 && !shown
				frame = n.full if n.full_area > 0 else {n.left, n.top, n.right, n.bottom}
			}
			// Partly shown, and moved since the last read: the content moves on its own, a
			// paging list turning to its page, a list bouncing back from its end. It is read
			// again, for up to a second: a drag would stop it there and carry it on past the
			// element (at the list's end, pull it out and set it bouncing again).
			moved := !seen || frame != seen_frame
			seen, seen_frame = partly, frame
			if partly && moved && time.tick_since(swiped) < time.Second do continue
			cover := -1
			if shown && clears < MAX_COVER_CLEARS do cover = covered_by(r, el)
			if !shown || cover >= 0 {
				if time.tick_now()._nsec >= end do break
				// The next drag waits for this one to show, up to 500 ms (an app can take a few
				// frames to move its content, and drags piling up could carry the element past
				// the screen), and on Android for it to have ended.
				since := time.tick_since(swiped)
				if since < gesture || (still && since < 500 * time.Millisecond) {
					time.sleep(20 * time.Millisecond)
					continue
				}
				// Still moving (bouncing back from the list's end, a slow device catching up):
				// read again, as a drag now would carry the content on past the element.
				if !resting {
					if unrest == {} do unrest = time.tick_now()
					unrest_reads += 1
					if unrest_reads <= 5 && time.tick_since(unrest) < 3 * time.Second do continue
				}
				unrest, unrest_reads = {}, 0
				// Nothing moved: no list there scrolls that way (sideways: the next line), or it
				// has nothing to scroll yet (a list still loading: its placeholders spring back)
				// or is at its end. The next drag waits for the screen to change, up to 2 s.
				if still && n_lines > 1 {
					line = (line + 1) % n_lines
					cx, cy, ex, ey = expand_values(lines[line])
				} else if still && r.dev.platform == .IOS {
					if stalled == {} do stalled = time.tick_now()
					if time.tick_since(stalled) < 2 * time.Second {
						time.sleep(100 * time.Millisecond)
						continue
					}
				}
				stalled = {}
				// Up and down, the start is placed again, from the screen's center, on the
				// screen as it is now: placed on a dialog's window while it closed (the app's
				// behind it left out of the read), every drag started there once it had gone,
				// and nothing scrolled (issue #25).
				if still && !sideways do cy, placed = r.h_px / 2, false
				if !sideways && !placed do cy, placed = drag_start(r, cx, cy, dir)
				// Shown under something drawn over it (a sticky footer or header), which would
				// take a tap: drag it just clear.
				tx, ty := ex, ey
				if cover >= 0 {
					tx, ty = clear_of(r, el, cover, cx, cy, ex, ey)
					clears += 1
				} else if el >= 0 {
					if bx, by, ok := bring_in(r, el, cx, cy, ex, ey); ok do tx, ty = bx, by
				}
				swiped, swiped_from, _ = time.tick_now(), watched(r, cx, cy, !sideways)
				last_sig = swiped_from
				note(r, "drag %d,%d -> %d,%d", cx, cy, tx, ty)
				if _, ok := op_swipe(r.c, cx, cy, tx, ty, SCROLL_DRAG_MS, cancel = !sideways); !ok do return AGENT_LOST
				continue
			}
			// The element was on screen before the drag too (centering it, clearing a cover):
			// the drag may not show yet, and a tap on a list that starts moving is taken to
			// stop it (React Native). Wait for it as before the next drag.
			since := time.tick_since(swiped)
			if since < gesture || (still && since < 500 * time.Millisecond) {
				time.sleep(20 * time.Millisecond)
				continue
			}
			// After a drag, a screen still as read is settled: no wait for a change to come.
			settle(r, d.settle_ms, no_change_ms = 0) or_return
			moving = false
		}
		el, found, ferr := try_find(r, d.sel, 0)
		if ferr != nil do return ferr
		if sideways && n_lines == 0 {
			lines, n_lines = side_lines(r, d.sel, dir)
			cx, cy, ex, ey = expand_values(lines[0])
		}
		if !sideways && !placed do cy, placed = drag_start(r, cx, cy, dir)
		tx, ty := ex, ey // the drag: from the screen center (sideways: the line) towards the edge
		if found {
			n := r.h.nodes[el]
			vis := visible_share(n, r.w, r.h_px)
			if d.center && vis > 0.1 && retry_center <= 4 {
				if near_center(n, dir, r.w, r.h_px) do return nil
				retry_center += 1
				// Just as far as brings it to the screen's center, at most a stride (a whole
				// stride carried an element on the third row of a grid past the center and off
				// screen).
				// (iOS: Android keeps its drags from the center, which centered it before.)
				if r.dev.platform == .Android {
				} else if sideways {
					stride := i32(abs(int(ex - cx)))
					tx = cx + clamp(r.w / 2 - (n.left + n.right) / 2, -stride, stride)
				} else {
					stride := i32(abs(int(ey - cy)))
					ty = cy + clamp(r.h_px / 2 - (n.top + n.bottom) / 2, -stride, stride)
				}
			} else if vis >= visibility {
				// Something drawn over it (a sticky footer or header) would take a tap: drag
				// it just clear.
				cover := covered_by(r, el) if clears < MAX_COVER_CLEARS else -1
				if cover < 0 do return nil
				tx, ty = clear_of(r, el, cover, cx, cy, ex, ey)
				clears += 1
			} else if bx, by, ok := bring_in(r, el, cx, cy, ex, ey); ok {
				tx, ty = bx, by
			}
		}
		swiped, swiped_from, _ = time.tick_now(), watched(r, cx, cy, !sideways)
		last_sig = swiped_from
		note(r, "drag %d,%d -> %d,%d", cx, cy, tx, ty)
		// Android: an up or down drag ends with a CANCEL (a starved emulator flung a long list
		// past its row on the lift); a sideways one lifts, for a paging list to snap.
		if _, ok := op_swipe(r.c, cx, cy, tx, ty, SCROLL_DRAG_MS, cancel = !sideways); !ok do return AGENT_LOST
		moving = true
		if time.tick_now()._nsec >= end do break
	}
	return fmt.aprintf("No visible element found: %s\n%s", evaluated(r, selector_description(d.sel)), screen_summary(r), allocator = r.alloc)
}

// iOS, up and down: a drag starts 70% of the way into the list under (x, y) (its part on
// screen) from the edge it heads to, rather than at the screen's center: each drag moves 1.4x
// as far (one from the center moved 40% of the screen), still inside the list, clear of a bar
// along its far edge. Only when that is farther from the edge than y (a short list's start
// would make a shorter drag). placed = false: no list there yet (a screen still loading).
// Not on Android: a drag there is injected at once, and the faster one flung the list now and
// then (row 39 to 145 in one drag, past the row looked for), where reads cost ~15 ms a drag
// anyway; iOS's play out in real time, and its reads cost ~200 ms.
// No list under (x, y), but one up or down elsewhere on screen (a bottom sheet's, below the
// screen's center: from the center, the drag pulled the sheet's edge or the scrim behind it,
// and nothing scrolled): the drag starts in the one nearest y, on Android a tenth of the way in
// from its edge nearest y (as long a drag as one from the center).
@(private = "file")
drag_start :: proc(r: ^Runner, x, y: i32, dir: Swipe_Dir) -> (start: i32, placed: bool) {
	sv := -1
	for k in r.h.order {
		n := r.h.nodes[k]
		if !scroll_container(n) || x < n.left || x >= n.right || y < n.top || y >= n.bottom do continue
		if sv < 0 || n.depth > r.h.nodes[sv].depth do sv = k
	}
	if sv >= 0 && r.dev.platform != .IOS do return y, true
	near := sv < 0
	if near {
		best: i32 = -1
		for k in r.h.order {
			n := r.h.nodes[k]
			if !n.kept || !scroll_container(n) || x < n.left || x >= n.right || scrolls_sideways(r, k) do continue
			top, bottom := max(n.top, 0), min(n.bottom, r.h_px)
			if bottom - top < r.w / 3 do continue
			off := top - y if top > y else y - bottom
			if sv < 0 || off < best do sv, best = k, off
		}
		if sv < 0 do return y, r.dev.platform != .IOS
	}
	top, bottom := max(r.h.nodes[sv].top, 0), min(r.h.nodes[sv].bottom, r.h_px)
	if r.dev.platform != .IOS {
		margin := (bottom - top) / 10
		return clamp(y, top + margin, bottom - margin), true
	}
	start = top + (bottom - top) * 7 / 10 if dir == .Up else top + (bottom - top) * 3 / 10
	if !near && ((dir == .Up && start <= y) || (dir == .Down && start >= y)) do start = y
	return start, true
}

// What tells a drag's effect: on iOS the drag's scroll view (scroll_signature); on Android
// the whole screen's hash, as before. With the iOS waits (for rest, for a list still
// loading), Android's drags flung its lists now and then on a starved emulator (row 105 to
// 239 in one drag), where speedrun as before found the row every time: Android keeps its
// scroll as it was until that is understood. empty: a list with no text yet.
@(private = "file")
watched :: proc(r: ^Runner, x, y: i32, vertical: bool) -> (sig: u64, empty: bool) {
	if r.dev.platform != .IOS do return r.h.hash, false
	return scroll_signature(r, x, y, vertical)
}

// The first and last texts of the list under (x, y): how far a drag went (note).
@(private = "file")
debug_list :: proc(r: ^Runner, x, y: i32) {
	sv := -1
	for k in r.h.order {
		n := r.h.nodes[k]
		if !scroll_container(n) || x < n.left || x >= n.right || y < n.top || y >= n.bottom do continue
		if sv < 0 || n.depth > r.h.nodes[sv].depth do sv = k
	}
	if sv < 0 do return
	first, last := "", ""
	for k in subtree(r, sv) do if t := r.h.nodes[k].text if r.h.nodes[k].text != "" else r.h.nodes[k].desc; t != "" && r.h.nodes[k].kept {
		if first == "" do first = t
		last = t
	}
	note(r, "list: %q .. %q", first, last)
}

// What a drag along the line through (x, y) moves, hashed: the texts and positions along that
// axis (tops when vertical, lefts sideways) of the nodes in the innermost scroll view there,
// else on the whole screen. An animation across the axis (a shimmer's sweep, a ticker) leaves
// it as it was; content that scrolled or came changes it.
@(private = "file")
scroll_signature :: proc(r: ^Runner, x, y: i32, vertical: bool) -> (sig: u64, empty: bool) {
	sv := -1
	for k in r.h.order {
		n := r.h.nodes[k]
		if !scroll_container(n) || x < n.left || x >= n.right || y < n.top || y >= n.bottom do continue
		if sv < 0 || n.depth > r.h.nodes[sv].depth do sv = k
	}
	nodes := subtree(r, sv) if sv >= 0 else r.h.order[:]
	h: u64 = 14695981039346656037
	empty = true // no text in it (a list re-rendering its rows)
	for k in nodes {
		n := r.h.nodes[k]
		if !n.kept do continue
		v := n.top if vertical else n.left
		h = (h ~ u64(u32(v))) * 1099511628211
		// A label counts as the row's text: Flutter's rows say theirs only as labels.
		for c in transmute([]u8)n.text do h = (h ~ u64(c)) * 1099511628211
		h = (h ~ u64('|')) * 1099511628211
		for c in transmute([]u8)n.desc do h = (h ~ u64(c)) * 1099511628211
		h = (h ~ u64('|')) * 1099511628211
		if n.text != "" || n.desc != "" do empty = false
	}
	return h, empty
}

@(private = "file")
swipe :: proc(r: ^Runner, c: ^Cmd, d: Swipe) -> Err {
	if dir, has := d.direction.?; has {
		if d.from != nil {
			el := find_element(r, d.from, c.optional, -1) or_return
			n := r.h.nodes[el]
			x, y := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
			if d.from.point != "" {
				p := eval(r, d.from.point) or_return
				ok: bool
				x, y, ok = relative_point(p, n)
				if !ok do return fmt.aprintf("invalid element-relative point `%s`", p, allocator = r.alloc)
			}
			ex, ey := edge_point(r, x, y, dir)
			return swipe_points(r, x, y, ex, ey, i32(d.duration), d.settle_ms)
		}
		w, h := f32(r.w), f32(r.h_px)
		x1, y1, x2, y2: f32
		switch dir {
		case .Up:    x1, y1, x2, y2 = w * 0.5, h * 0.5, w * 0.5, h * 0.1
		case .Down:  x1, y1, x2, y2 = w * 0.5, h * 0.2, w * 0.5, h * 0.9
		case .Right: x1, y1, x2, y2 = w * 0.1, h * 0.5, w * 0.9, h * 0.5
		case .Left:  x1, y1, x2, y2 = w * 0.9, h * 0.5, w * 0.1, h * 0.5
		}
		return swipe_points(r, i32(x1), i32(y1), i32(x2), i32(y2), i32(d.duration), d.settle_ms)
	}
	s := eval(r, d.start) or_return
	e := eval(r, d.end) or_return
	x1, y1, ok1 := parse_point(s, r.w, r.h_px)
	x2, y2, ok2 := parse_point(e, r.w, r.h_px)
	if !ok1 || !ok2 do return fmt.aprintf("invalid swipe coordinates `%s` -> `%s`", s, e, allocator = r.alloc)
	return swipe_points(r, x1, y1, x2, y2, i32(d.duration), d.settle_ms)
}

// Like `adb shell input swipe`: the content keeps the gesture's speed and flings.
@(private = "file")
swipe_points :: proc(r: ^Runner, x1, y1, x2, y2, duration: i32, settle_ms: Maybe(int)) -> Err {
	res, ok := op_swipe(r.c, x1, y1, x2, y2, duration, fling = true)
	if !ok do return AGENT_LOST
	if res.moves > 0 do note(r, "the swipe played out in %d ms (%d asked): %d moves, at most %d ms apart", res.gesture_ms, duration, res.moves, res.gap_ms)
	touch_taken(r, res, x1, y1) or_return
	return settle(r, settle_ms)
}

@(private = "file")
swipe_for_scroll :: proc(d: Swipe_Dir) -> Swipe_Dir {
	switch d {
	case .Down:  return .Up
	case .Up:    return .Down
	case .Left:  return .Right
	case .Right: return .Left
	}
	return .Up
}

// A swipe from an element's point in a direction: to 10% / 90% of the screen.
@(private = "file")
edge_point :: proc(r: ^Runner, x, y: i32, dir: Swipe_Dir) -> (i32, i32) {
	switch dir {
	case .Up:    return x, i32(f32(r.h_px) * 0.1)
	case .Down:  return x, i32(f32(r.h_px) * 0.9)
	case .Right: return i32(f32(r.w) * 0.9), y
	case .Left:  return i32(f32(r.w) * 0.1), y
	}
	return x, y
}

settle :: proc(r: ^Runner, timeout_ms: Maybe(int) = nil, no_change_ms: i32 = SETTLE_NO_CHANGE_MS) -> Err {
	_, err := settle_status(r, timeout_ms, no_change_ms)
	return err
}

settle_status :: proc(r: ^Runner, timeout_ms: Maybe(int) = nil, no_change_ms: i32 = SETTLE_NO_CHANGE_MS) -> (Settle_Result, Err) {
	timeout := i32(SETTLE_TIMEOUT_MS)
	if t, has := timeout_ms.?; has do timeout = i32(t)
	res, ok := op_settle(r.c, SETTLE_QUIET_MS, no_change_ms, timeout)
	if !ok do return {status = .Timeout}, AGENT_LOST
	r.settled_unread = true
	if res.js_ran_us > 0 do r.react_native = true
	note(r, "settle %v%s: ui done %d ms, waited %d ms, %d frames, %d probes (max %d ms), %d events%s%s", res.status, " (an endless animation left out)" if res.method == .Restless else "", res.ui_done_us / 1000, res.waited_us / 1000, res.frames, res.probes, res.probe_max_us / 1000, res.events, fmt.tprintf(", JavaScript busy %d ms", res.js_us / 1000) if res.js_us > 0 else "", fmt.tprintf(", JavaScript ran %d ms", res.js_ran_us / 1000) if res.js_ran_us >= 1000 else "")
	return res, nil
}

// ---- conditions and lookups -----------------------------------------------------------

// A condition's own `timeout` (speedrun's field), else -1: the default for conditions.
@(private = "file")
condition_limit :: proc(r: ^Runner, cond: Condition) -> (i64, Err) {
	t, has := cond.timeout.?
	if !has do return -1, nil
	return parse_timeout(r, t)
}

// A condition (`when:`, runFlow/repeat). `timeout` < 0: the default for conditions (7 s, or
// SPEEDRUN_CONDITION_TIMEOUT_MS), always shortened by the time since the last interaction;
// to no less than `floor` (an assertion's, LOOKUP_FLOOR_MS) for an element to show.
@(private = "file")
condition_met :: proc(r: ^Runner, cond: Condition, optional: bool, timeout: i64, floor: i64 = 0) -> (met: bool, err: Err) {
	if p, has := cond.platform.?; has && !strings.equal_fold(p, platform_name(r.dev.platform)) do return false, nil
	if s, has := cond.script.?; has {
		v := eval(r, s) or_return
		if strings.trim_space(v) == "" || strings.equal_fold(v, "false") || v == "undefined" || v == "null" do return false, nil
		if f, ok := strconv.parse_f64(v); ok && f == 0 do return false, nil
	}
	limit := timeout if timeout >= 0 else condition_timeout(r)
	if cond.visible != nil {
		i, found := try_find(r, cond.visible, 0) or_return
		if found && r.h.unsettled && !untouched(r, i) {
			settle(r, no_change_ms = 0) or_return // as find_element
			_, found = try_find(r, cond.visible, 0) or_return
		}
		if !found {
			_, found = try_find(r, cond.visible, max(adjusted(r, limit), min(floor, limit))) or_return
			if !found do return false, nil
			// It appeared while the check waited (a popup presenting): let it come to rest, as
			// find_element does, or the tap that follows lands mid-transition and is lost.
			settle(r, no_change_ms = 0) or_return
		}
	}
	if cond.not_visible != nil {
		end := time.tick_now()._nsec + adjusted(r, limit) * 1_000_000
		// Web: gone from a page that is quiet (nothing changed since its last settle, nothing
		// under way: no request, timer or animation) stays gone; Maestro looks for it for 500 ms.
		if r.dev.platform == .Web {
			settled := false
			for {
				_, found := try_find(r, cond.not_visible, 0) or_return
				// Still changing: settled once, then read again (a page that changes every few
				// hundred milliseconds is never quiet for long).
				if !found && (!r.h.unsettled || settled) do return true, nil
				if !found {
					settle(r, no_change_ms = 0) or_return
					settled = true
					continue
				}
				left := (end - time.tick_now()._nsec) / 1_000_000
				if left <= 0 do return false, nil
				if _, ok := op_web_change(r.c, left); !ok do return false, AGENT_LOST
			}
		}
		for {
			_, found := try_find(r, cond.not_visible, 500) or_return
			if !found do break
			if time.tick_now()._nsec >= end do return false, nil
		}
	}
	return true, nil
}

// How long a `when:` waits for its element to show (or go): 7 s, or less with
// SPEEDRUN_CONDITION_TIMEOUT_MS, for flows full of "dismiss it if it shows" checks whose
// popups come early or not at all: each check after an action otherwise waits out the 7 s.
@(private = "file")
condition_timeout :: proc(r: ^Runner) -> i64 {
	if r.condition_ms > 0 do return r.condition_ms
	r.condition_ms = OPTIONAL_LOOKUP_TIMEOUT_MS
	if v, ok := strconv.parse_i64(os.get_env("SPEEDRUN_CONDITION_TIMEOUT_MS", context.temp_allocator)); ok && v >= 0 {
		r.condition_ms = max(v, 1) // 1 ms: a single read
	}
	return r.condition_ms
}

@(private = "file")
adjusted :: proc(r: ^Runner, ms: i64) -> i64 {
	return max(0, ms - i64(us(r.last_interaction) / 1000))
}

// Polls the hierarchy until the selector matches. `timeout` < 0:
// the lookup default (17 s, optional 7 s) shortened by the time since the last interaction,
// to no less than LOOKUP_FLOOR_MS unless optional.
find_element :: proc(r: ^Runner, sel: ^Selector, optional: bool, timeout: i64) -> (idx: int, err: Err) {
	limit := timeout if timeout >= 0 else adjusted(r, OPTIONAL_LOOKUP_TIMEOUT_MS if optional else LOOKUP_TIMEOUT_MS)
	if timeout < 0 && !optional do limit = max(limit, LOOKUP_FLOOR_MS)
	i, found := try_find(r, sel, 0) or_return
	// Found at once on a screen that changed after the last settle (a popup that came up just
	// after it, still sliding in, takes no tap yet): settle, then find it again; unless the
	// change is away from the element (untouched).
	if found && r.h.unsettled && !untouched(r, i) {
		settle(r, no_change_ms = 0) or_return
		i, found = try_find(r, sel, 0) or_return
	}
	if !found {
		start := time.tick_now()
		i, found = try_find(r, sel, limit) or_return
		// It appeared while the lookup waited: the screen is changing, and an element enters
		// the hierarchy at its final place while it may still slide in (a sheet presented
		// once a payment SDK has loaded; a tap mid-slide hits what is behind). Settle, then
		// find it again where it rests.
		if found {
			settle(r, no_change_ms = 0) or_return
			left := limit - i64(time.tick_since(start) / time.Millisecond)
			i, found = try_find(r, sel, max(left, 1_000)) or_return
		}
	}
	if !found {
		return -1, fmt.aprintf("Element not found: %s\n%s", evaluated(r, filter_description(sel)), screen_summary(r), allocator = r.alloc)
	}
	return i, nil
}

// One read at least, then re-reads until found or `timeout_ms` passes.
try_find :: proc(r: ^Runner, sel: ^Selector, timeout_ms: i64) -> (idx: int, found: bool, err: Err) {
	end := time.tick_now()._nsec + timeout_ms * 1_000_000
	current := screen_current(r)
	for {
		if !current && !read_screen(r) do return -1, false, AGENT_LOST
		current = false
		i := select(r, sel) or_return
		if i >= 0 do return i, true, nil
		if time.tick_now()._nsec >= end do return -1, false, nil
		// Web: the next read once the page changes, not before.
		if r.dev.platform == .Web {
			if _, ok := op_web_change(r.c, (end - time.tick_now()._nsec) / 1_000_000); !ok do return -1, false, AGENT_LOST
		}
	}
}

// iOS gives each element its whole frame, also where a scroll view clips it (a list's header
// scrolled above its top edge stays "on screen"): bounds are cut to the scroll views around
// them, as Android's are. What a list does not show is then not visible, and a tap aims at
// the part that shows. Nodes come parents first.
@(private = "file")
clip_to_scroll_views :: proc(r: ^Runner) {
	Clip :: struct { left, top, right, bottom: i32 }
	clips := make([]Clip, len(r.h.nodes), context.temp_allocator)
	for &n, k in r.h.nodes {
		c := Clip{min(i32), min(i32), max(i32), max(i32)}
		if n.parent >= 0 do c = clips[n.parent]
		area := f64(n.right - n.left) * f64(n.bottom - n.top)
		frame := [4]i32{n.left, n.top, n.right, n.bottom}
		n.left, n.top = clamp(n.left, c.left, c.right), clamp(n.top, c.top, c.bottom)
		n.right, n.bottom = clamp(n.right, n.left, c.right), clamp(n.bottom, n.top, c.bottom)
		if f64(n.right - n.left) * f64(n.bottom - n.top) != area do n.full_area, n.full = area, frame
		switch n.class {
		case "ScrollView", "Table", "CollectionView":
			c = {n.left, n.top, n.right, n.bottom}
		}
		// Web: an element that clips its overflowing content (agent.js marks it scrollable).
		if r.dev.platform == .Web && .Scrollable in n.flags do c = {n.left, n.top, n.right, n.bottom}
		clips[k] = c
	}
}

// The last hierarchy read, briefly: each window, then the texts on screen.
screen_summary :: proc(r: ^Runner) -> string {
	b := strings.builder_make(r.alloc)
	strings.write_string(&b, "      screen:")
	for root in r.h.roots {
		n := r.h.nodes[root]
		fmt.sbprintf(&b, " [%s %d,%d-%d,%d]", n.class[strings.last_index_byte(n.class, '.') + 1:], n.left, n.top, n.right, n.bottom)
	}
	shown := 0
	for i in r.h.order {
		n := r.h.nodes[i]
		label := n.text if n.text != "" else n.desc
		if label == "" do continue
		fmt.sbprintf(&b, "%s\"%s\"", " | " if shown > 0 else "\n      texts: ", label)
		shown += 1
		if shown == 15 do break
	}
	return strings.to_string(b)
}

// The selector's description, used in "Element not found: ..."
@(private = "file")
filter_description :: proc(s: ^Selector) -> string {
	parts := make([dynamic]string, 0, 4, context.temp_allocator)
	if t, ok := s.text.?; ok do append(&parts, fmt.tprintf("Text matching regex: %s", t))
	if t, ok := s.id.?; ok do append(&parts, fmt.tprintf("Id matching regex: %s", t))
	if t, ok := s.css.?; ok do append(&parts, fmt.tprintf("CSS: %s", t))
	if s.below != nil do append(&parts, fmt.tprintf("Below: %s", selector_description(s.below)))
	if s.above != nil do append(&parts, fmt.tprintf("Above: %s", selector_description(s.above)))
	if s.left_of != nil do append(&parts, fmt.tprintf("Left of: %s", selector_description(s.left_of)))
	if s.right_of != nil do append(&parts, fmt.tprintf("Right of: %s", selector_description(s.right_of)))
	if s.contains_child != nil do append(&parts, fmt.tprintf("Contains child: %s", selector_description(s.contains_child)))
	if s.child_of != nil do append(&parts, fmt.tprintf("Child of: %s", selector_description(s.child_of)))
	if len(s.traits) > 0 do append(&parts, trait_names(s.traits[:]))
	if t, ok := s.index.?; ok do append(&parts, fmt.tprintf("Index: %s", t))
	if v, ok := s.enabled.?; ok do append(&parts, "Enabled" if v else "Disabled")
	if v, ok := s.selected.?; ok do append(&parts, "Selected" if v else "Not selected")
	if v, ok := s.checked.?; ok do append(&parts, "Checked" if v else "Not checked")
	if v, ok := s.focused.?; ok do append(&parts, "Focused" if v else "Not focused")
	return strings.join(parts[:], ", ", context.temp_allocator)
}

// ---- matching ------------------------------------------------------------------------

// Index of the element `sel` picks on the current hierarchy, or -1.
@(private = "file")
select :: proc(r: ^Runner, sel: ^Selector) -> (idx: int, err: Err) {
	nodes := r.h.order[:]
	if sel.child_of != nil {
		parent := resolve_parent(r, sel.child_of) or_return
		if parent < 0 do return -1, nil
		nodes = subtree(r, parent)
	}
	res := apply(r, sel, nodes) or_return
	return res[0] if len(res) > 0 else -1, nil
}

@(private = "file")
resolve_parent :: proc(r: ^Runner, s: ^Selector) -> (idx: int, err: Err) {
	nodes := r.h.order[:]
	if s.child_of != nil {
		gp := resolve_parent(r, s.child_of) or_return
		if gp < 0 do return -1, nil
		nodes = subtree(r, gp)
	}
	res := apply(r, s, nodes) or_return
	return res[0] if len(res) > 0 else -1, nil
}

// The node and its kept descendants, pre-order.
subtree :: proc(r: ^Runner, root: int) -> []int {
	out: [dynamic]int
	out.allocator = context.temp_allocator
	stack: [dynamic]int
	stack.allocator = context.temp_allocator
	append(&stack, root)
	for len(stack) > 0 {
		i := pop(&stack)
		append(&out, i)
		ch := r.h.nodes[i].children
		#reverse for c in ch do append(&stack, c)
	}
	return out[:]
}

// The full filter of one selector over `nodes`, in the order flows rely on.
apply :: proc(r: ^Runner, s: ^Selector, nodes: []int) -> (res: []int, err: Err) {
	text_rx, id_rx: ^Rx
	if t, ok := s.text.?; ok do text_rx = compile(r, eval(r, t) or_return) or_return
	if t, ok := s.id.?; ok do id_rx = compile(r, eval(r, t) or_return) or_return
	_, hw := s.width.?
	_, hh := s.height.?
	_, he := s.enabled.?
	_, hs := s.selected.?
	_, hc := s.checked.?
	_, hf := s.focused.?
	css: []bool
	if sel, has := s.css.?; has do css = css_matches(r, eval(r, sel) or_return) or_return
	has_basic := text_rx != nil || id_rx != nil || hw || hh || he || hs || hc || hf || len(s.traits) > 0 || css != nil

	out: [dynamic]int
	out.allocator = context.temp_allocator
	if has_basic {
		// deepestMatchingElement: matches with no matching descendant, in pre-order.
		memo := make([]i8, len(r.h.nodes), context.temp_allocator) // 0 unknown, 1 a match in its subtree, 2 none
		for n in nodes do deepest(r, s, text_rx, id_rx, css, n, &out, memo)
	} else {
		append(&out, ..nodes)
	}

	// Relative filters intersect, keeping the order above.
	relative :: proc(r: ^Runner, other: ^Selector, nodes: []int, out: ^[dynamic]int, pred: proc(a, b: H_Node) -> bool) -> Err {
		others := apply(r, other, nodes) or_return
		keep := make([]bool, len(r.h.nodes), context.temp_allocator)
		for n in nodes {
			a := r.h.nodes[n]
			if !has_bounds(a) do continue
			for o in others do if has_bounds(r.h.nodes[o]) && pred(a, r.h.nodes[o]) {
				keep[n] = true
				break
			}
		}
		k := 0
		for n in out do if keep[n] {
			out[k] = n
			k += 1
		}
		resize(out, k)
		return nil
	}
	if s.below != nil do relative(r, s.below, nodes, &out, proc(a, b: H_Node) -> bool {return a.top > b.top}) or_return
	if s.above != nil do relative(r, s.above, nodes, &out, proc(a, b: H_Node) -> bool {return a.top < b.top}) or_return
	if s.left_of != nil do relative(r, s.left_of, nodes, &out, proc(a, b: H_Node) -> bool {return a.left < b.left}) or_return
	if s.right_of != nil do relative(r, s.right_of, nodes, &out, proc(a, b: H_Node) -> bool {return a.left > b.left}) or_return
	if s.contains_child != nil {
		kids := apply(r, s.contains_child, nodes) or_return
		is_kid := make([]bool, len(r.h.nodes), context.temp_allocator)
		for k in kids do is_kid[k] = true
		k := 0
		for n in out {
			for c in r.h.nodes[n].children do if is_kid[c] {
				out[k] = n
				k += 1
				break
			}
		}
		resize(&out, k)
	}
	if len(s.contains_descendants) > 0 {
		k := 0
		for n in out {
			all := true
			for d in s.contains_descendants {
				hit := false
				for c in r.h.nodes[n].children {
					sub := apply(r, d, subtree(r, c)) or_return
					if len(sub) > 0 {
						hit = true
						break
					}
				}
				if !hit {
					all = false
					break
				}
			}
			if all {
				out[k] = n
				k += 1
			}
		}
		resize(&out, k)
	}
	// Without a text, id or size, a relative filter comes first among the filters, and its
	// order is kept: the nearest element first (centers' distance, to the nearest anchor).
	// Then deepestMatchingElement: matches with no other match below them.
	if text_rx == nil && id_rx == nil && !hw && !hh && css == nil {
		by_distance(r, s, nodes, out[:]) or_return
		inner := make([]bool, len(r.h.nodes), context.temp_allocator) // has a match below it
		for n in out do for p := r.h.nodes[n].parent; p >= 0; p = r.h.nodes[p].parent do inner[p] = true
		k := 0
		for n in out do if !inner[n] {
			out[k] = n
			k += 1
		}
		resize(&out, k)
	}

	if idx_s, has := s.index.?; has {
		v := eval(r, idx_s) or_return
		f, ok := strconv.parse_f64(strings.trim_space(v))
		if !ok do return nil, fmt.aprintf("index must be a number, got `%s`", v, allocator = r.alloc)
		idx := int(f)
		// INDEX_COMPARATOR: by top, then left; nodes without bounds last.
		sorted := sort_by_position(r, out[:])
		resolved := idx if idx >= 0 else len(sorted) + idx
		if resolved < 0 || resolved >= len(sorted) do return nil, nil
		one := make([]int, 1, context.temp_allocator)
		one[0] = sorted[resolved]
		return one, nil
	}
	// clickableFirst: a stable sort, clickable nodes before the others.
	clickable: [dynamic]int
	clickable.allocator = context.temp_allocator
	for n in out do if .Clickable in r.h.nodes[n].flags do append(&clickable, n)
	for n in out do if .Clickable not_in r.h.nodes[n].flags do append(&clickable, n)
	return clickable[:], nil
}

// Orders `list` (stably) by the distance from each node's center to the nearest center of the
// first relative filter's anchors that it lies below / above / left / right of. No relative
// filter: unchanged.
@(private = "file")
by_distance :: proc(r: ^Runner, s: ^Selector, nodes: []int, list: []int) -> Err {
	other: ^Selector
	pred: proc(a, b: H_Node) -> bool
	switch {
	case s.below != nil:    other, pred = s.below, proc(a, b: H_Node) -> bool {return a.top > b.top}
	case s.above != nil:    other, pred = s.above, proc(a, b: H_Node) -> bool {return a.top < b.top}
	case s.left_of != nil:  other, pred = s.left_of, proc(a, b: H_Node) -> bool {return a.left < b.left}
	case s.right_of != nil: other, pred = s.right_of, proc(a, b: H_Node) -> bool {return a.left > b.left}
	case:                   return nil
	}
	anchors := apply(r, other, nodes) or_return
	Keyed :: struct {
		i: int,
		d: f64,
	}
	keyed := make([]Keyed, len(list), context.temp_allocator)
	for n, k in list {
		a := r.h.nodes[n]
		keyed[k] = {n, math.F64_MAX}
		for o in anchors {
			b := r.h.nodes[o]
			if !has_bounds(b) || !pred(a, b) do continue
			dx := f64(a.left + a.right - b.left - b.right) / 2
			dy := f64(a.top + a.bottom - b.top - b.bottom) / 2
			keyed[k].d = min(keyed[k].d, math.sqrt(dx * dx + dy * dy))
		}
	}
	slice.stable_sort_by(keyed, proc(a, b: Keyed) -> bool {return a.d < b.d})
	for k, j in keyed do list[j] = k.i
	return nil
}

@(private = "file")
sort_by_position :: proc(r: ^Runner, list: []int) -> []int {
	Keyed :: struct {
		i:    int,
		y, x: i64,
	}
	keyed := make([]Keyed, len(list), context.temp_allocator)
	for n, k in list {
		h := r.h.nodes[n]
		keyed[k] = {n, i64(h.top), i64(h.left)} if has_bounds(h) else {n, i64(max(i32)), i64(max(i32))}
	}
	slice.stable_sort_by(keyed, proc(a, b: Keyed) -> bool {
		return a.y < b.y || (a.y == b.y && a.x < b.x)
	})
	out := make([]int, len(list), context.temp_allocator)
	for k, j in keyed do out[j] = k.i
	return out
}

@(private = "file")
deepest :: proc(r: ^Runner, s: ^Selector, text_rx, id_rx: ^Rx, css: []bool, n: int, out: ^[dynamic]int, memo: []i8) -> bool {
	// Each node once: the list holds whole subtrees, and a walk from each of their nodes went
	// through the nodes below it again.
	if memo[n] != 0 do return memo[n] == 1
	found := false
	for c in r.h.nodes[n].children do if deepest(r, s, text_rx, id_rx, css, c, out, memo) do found = true
	if !found && (css == nil || css[n]) && basic_match(r, s, text_rx, id_rx, r.h.nodes[n]) {
		append(out, n)
		found = true
	}
	memo[n] = 1 if found else 2
	return found
}

@(private = "file")
basic_match :: proc(r: ^Runner, s: ^Selector, text_rx, id_rx: ^Rx, n: H_Node) -> bool {
	if text_rx != nil {
		// Text matches: text, hint, content description, or a non-empty error.
		if !(text_match(text_rx, n.text) || text_match(text_rx, n.hint) || text_match(text_rx, n.desc) ||
			   (n.error != "" && text_match(text_rx, n.error))) {
			return false
		}
	}
	if id_rx != nil {
		suffix := n.id[strings.last_index_byte(n.id, '/') + 1:]
		if !(rx_full(id_rx, n.id) || rx_full(id_rx, suffix)) do return false
	}
	if v, ok := s.enabled.?; ok && (.Enabled in n.flags) != v do return false
	if v, ok := s.selected.?; ok && (.Selected in n.flags) != v do return false
	if v, ok := s.checked.?; ok && (.Checked in n.flags) != v do return false
	if v, ok := s.focused.?; ok && (.Focused in n.flags) != v do return false
	_, hw := s.width.?
	_, hh := s.height.?
	if hw || hh {
		if !has_bounds(n) do return false
		tol := s.tolerance.? or_else 0
		if w, ok := s.width.?; ok && abs(int(n.right - n.left) - w) > tol do return false
		if h, ok := s.height.?; ok && abs(int(n.bottom - n.top) - h) > tol do return false
	}
	// Traits. Every element has a text attribute in the hierarchy flows see (empty when it
	// shows none), so `text` keeps them all.
	for t in s.traits {
		switch t {
		case .TEXT:
		case .SQUARE:
			if !has_bounds(n) do return false
			off := 1 - f32(n.right - n.left) / f32(n.bottom - n.top) // NaN or ±Inf when flat
			if !(off < 0.03 && off > -0.03) do return false
		case .LONG_TEXT:
			if strings.rune_count(n.text) <= 200 do return false
		}
	}
	return true
}

@(private = "file")
text_match :: proc(rx: ^Rx, value: string) -> bool {
	if rx_full(rx, value) do return true
	if !strings.contains_rune(value, '\n') do return false
	stripped, _ := strings.replace_all(value, "\n", " ", context.temp_allocator)
	return rx_full(rx, stripped)
}

// The regex engine's scratch and captures for one match, freed before the next. A lookup
// matches every node on every read while it waits, and a flow does not free the temp
// allocator: there it grew ~9 MB a read, past 1 GB in seconds on Android (issue #1).
@(private = "file", thread_local)
rx_scratch: virtual.Arena

// regex.matches(value) || regex.pattern == value
rx_full :: proc(rx: ^Rx, value: string) -> bool {
	if rx.literal do return strings.equal_fold(rx.pattern, value)
	if value == rx.pattern do return true
	if value == "" do return rx.empty
	return parts_match(rx.parts, value)
}

@(private = "file")
parts_match :: proc(parts: []regex.Regular_Expression, value: string) -> bool {
	scratch := virtual.arena_allocator(&rx_scratch)
	for re in parts {
		virtual.arena_free_all(&rx_scratch)
		if _, ok := regex.match(re, value, scratch, scratch); ok do return true
	}
	return false
}

// Java patterns Odin's regex engine lacks: rejected rather than matched differently.
JAVA_ONLY_REGEX :: []string{"(?=", "(?!", "(?<=", "(?<!", "(?<", "(?>", "(?i", "(?s", "(?m", "(?u", "(?x", "(?-", "\\p{", "\\P{", "\\Q", "\\k<", "++", "*+", "?+", "}+"}

compile :: proc(r: ^Runner, pattern: string) -> (rx: ^Rx, err: Err) {
	if cached, ok := &r.regexes[pattern]; ok do return cached, nil
	engine := java_escapes(pattern)
	for j in JAVA_ONLY_REGEX do if strings.contains(engine, j) {
		return nil, fmt.aprintf("regex `%s` uses `%s`, which this runner's regex engine does not support", shortened(pattern), j, allocator = r.alloc)
	}
	pattern := strings.clone(pattern, r.alloc) // the key outlives a caller's temporary string
	entry := Rx {
		pattern = pattern,
	}
	parts := make([dynamic]regex.Regular_Expression, r.alloc)
	switch e in compile_parts(top_alternatives(non_capturing(engine)), &parts, r.alloc) {
	case nil:
		entry.parts = parts[:]
		if len(parts) > 1 do note(r, "regex `%s` (%d characters) compiled in %d parts", shortened(pattern), len(pattern), len(parts))
	case regex.Compiler_Error:
		limit := "more than 32767 instructions" if e == .Program_Too_Big else "more than 255 character classes"
		return nil, fmt.aprintf("regex `%s` (%d characters) is too big for this runner's regex engine: a part of it without a top-level `|` compiles to %s", shortened(pattern), len(pattern), limit, allocator = r.alloc)
	case regex.Parser_Error, regex.Creation_Error:
		// A pattern that does not parse is invalid in Java too (all but an empty group, `()`):
		// it matches as text, as flows expect.
		entry.literal = true
		note(r, "regex `%s` does not compile (%v): matched as text", shortened(pattern), e)
	}
	entry.empty = pattern == "" || parts_match(entry.parts, "")
	r.regexes[pattern] = entry
	return &r.regexes[pattern], nil
}

// Java syntax the engine lacks but that means the same as something it has: `\uHHHH`,
// `\xHH` and `\x{H...}` become the character itself, and the inline flags i, s and u go (the
// engine always ignores case, and its `.` already matches a line break); `(?s:...)` becomes
// `(?:...)`. Other flags (m, x, -i) stay, and JAVA_ONLY_REGEX rejects them.
@(private = "file")
java_escapes :: proc(pattern: string) -> string {
	if !strings.contains(pattern, "\\u") && !strings.contains(pattern, "\\x") && !strings.contains(pattern, "(?") do return pattern
	b := strings.builder_make(context.temp_allocator)
	in_class := false
	for i := 0; i < len(pattern); i += 1 {
		c := pattern[i]
		if c == '\\' && i + 1 < len(pattern) {
			hex, end := "", i + 2
			switch pattern[i + 1] {
			case 'u':
				if i + 6 <= len(pattern) do hex, end = pattern[i + 2:i + 6], i + 6
			case 'x':
				if i + 2 < len(pattern) && pattern[i + 2] == '{' {
					if close := strings.index_byte(pattern[i + 3:], '}'); close > 0 do hex, end = pattern[i + 3:i + 3 + close], i + 4 + close
				} else if i + 4 <= len(pattern) {
					hex, end = pattern[i + 2:i + 4], i + 4
				}
			}
			if v, ok := strconv.parse_u64_of_base(hex, 16); ok && hex != "" && v <= 0x10FFFF {
				ch := rune(v)
				if ch < 0x80 && strings.contains_rune(`\.+*?()|[]{}^$-/`, ch) do strings.write_byte(&b, '\\')
				strings.write_rune(&b, ch)
				i = end - 1
				continue
			}
			strings.write_byte(&b, c)
			strings.write_byte(&b, pattern[i + 1])
			i += 1
			continue
		}
		switch {
		case in_class:
			if c == ']' do in_class = false
		case c == '[':
			in_class = true
		case c == '(' && strings.has_prefix(pattern[i:], "(?"):
			j := i + 2
			for j < len(pattern) && strings.contains_rune("isu", rune(pattern[j])) do j += 1
			if j > i + 2 && j < len(pattern) && pattern[j] == ')' {
				i = j
				continue
			}
			if j > i + 2 && j < len(pattern) && pattern[j] == ':' {
				strings.write_string(&b, "(?:")
				i = j
				continue
			}
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

// Alternatives compiled as one program or, past the engine's limits (32767 instructions, 255
// character classes), in halves: a list of thousands of alternatives is a valid pattern.
@(private = "file")
compile_parts :: proc(alts: []string, out: ^[dynamic]regex.Regular_Expression, alloc: mem.Allocator) -> regex.Error {
	src := fmt.tprintf("^(?:%s)$", strings.join(alts, "|", context.temp_allocator))
	re, err := regex.create(src, {.Case_Insensitive, .Unicode}, alloc, context.temp_allocator)
	if err == nil {
		append(out, re)
		return nil
	}
	if _, limit := err.(regex.Compiler_Error); !limit || len(alts) == 1 do return err
	compile_parts(alts[:len(alts) / 2], out, alloc) or_return
	return compile_parts(alts[len(alts) / 2:], out, alloc)
}

// The pattern's groups made non-capturing: a match keeps no captures, and the engine allows
// only 10 capturing groups. A class ends at its first unescaped `]` and a repetition at its
// `}`, as the engine reads them.
@(private = "file")
non_capturing :: proc(pattern: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	closer := byte(0) // inside a class (`]`) or a repetition (`}`)
	for i := 0; i < len(pattern); i += 1 {
		c := pattern[i]
		strings.write_byte(&b, c)
		switch {
		case c == '\\' && i + 1 < len(pattern):
			i += 1
			strings.write_byte(&b, pattern[i])
		case closer != 0:
			if c == closer do closer = 0
		case c == '[':
			closer = ']'
		case c == '{':
			closer = '}'
		case c == '(' && (i + 1 == len(pattern) || pattern[i + 1] != '?'):
			strings.write_string(&b, "?:")
		}
	}
	return strings.to_string(b)
}

// The pattern split at its top-level `|`.
@(private = "file")
top_alternatives :: proc(pattern: string) -> []string {
	alts := make([dynamic]string, context.temp_allocator)
	depth, start := 0, 0
	closer := byte(0)
	for i := 0; i < len(pattern); i += 1 {
		switch c := pattern[i]; {
		case c == '\\':
			i += 1
		case closer != 0:
			if c == closer do closer = 0
		case c == '[':
			closer = ']'
		case c == '{':
			closer = '}'
		case c == '(':
			depth += 1
		case c == ')':
			depth -= 1
		case c == '|' && depth == 0:
			append(&alts, pattern[start:i])
			start = i + 1
		}
	}
	append(&alts, pattern[start:])
	return alts[:]
}

// A pattern as messages show it: its first 100 characters.
@(private = "file")
shortened :: proc(pattern: string) -> string {
	if len(pattern) <= 100 do return pattern
	cut := 100
	for cut > 0 && !utf8.rune_start(pattern[cut]) do cut -= 1
	return fmt.tprintf("%s…", pattern[:cut])
}

// Web: the nodes of the last read a CSS selector matches (Maestro's css filter: the page's
// querySelectorAll, matched to the hierarchy's elements), asked once per read.
@(private = "file")
css_matches :: proc(r: ^Runner, selector: string) -> (hits: []bool, err: Err) {
	if r.dev.platform != .Web do return nil, "the `css` selector is for web flows"
	if r.css_read != r.reads {
		r.css_hits = make(map[string][]bool, 4, r.alloc)
		r.css_read = r.reads
	}
	if cached, ok := r.css_hits[selector]; ok do return cached, nil
	indices, msg, ok := op_web_css(r.c, selector, context.temp_allocator)
	if !ok do return nil, AGENT_LOST
	if msg != "" do return nil, fmt.aprintf("Invalid CSS selector `%s`: %s", selector, msg, allocator = r.alloc)
	hits = make([]bool, len(r.h.nodes), r.alloc)
	for i in indices do if int(i) < len(hits) do hits[i] = true
	r.css_hits[strings.clone(selector, r.alloc)] = hits
	return hits, nil
}

// Web: an <option> of a focused <select>, placed out of the page (agent.js, as Maestro's
// synthetic nodes, which its bounds filter keeps).
synthetic_option :: proc(r: ^Runner, n: H_Node) -> bool {
	return r.dev.platform == .Web && n.class == "option" && n.left >= WEB_SYNTHETIC && n.top >= WEB_SYNTHETIC
}

has_bounds :: proc(n: H_Node) -> bool {
	return n.right > n.left || n.bottom > n.top || n.left != 0 || n.top != 0
}

// The share of the element's area on screen (0-1).
@(private = "file")
visible_pct :: proc(n: H_Node, w, h: i32) -> f64 {
	bw, bh := n.right - n.left, n.bottom - n.top
	if bw == 0 && bh == 0 do return 0
	if n.left <= 0 && n.top <= 0 && n.right >= w && n.bottom >= h do return 1
	vx := max(0, min(n.right, w) - max(n.left, 0))
	vy := max(0, min(n.bottom, h) - max(n.top, 0))
	area := f64(bw) * f64(bh)
	if area == 0 do return 0
	return f64(vx) * f64(vy) / area
}

// visible_pct, of the whole element where a scroll view cut its frame (iOS): a row half
// under a list's edge is half visible, as Maestro measures it on iOS (and a tap at its
// visible part's center can land in the home indicator's strip, where iOS loses the next
// tap).
visible_share :: proc(n: H_Node, w, h: i32) -> f64 {
	if n.full_area <= 0 do return visible_pct(n, w, h)
	vx := max(0, min(n.right, w) - max(n.left, 0))
	vy := max(0, min(n.bottom, h) - max(n.top, 0))
	return f64(vx) * f64(vy) / n.full_area
}

// Whether the element is near the screen's center along the scroll direction.
@(private = "file")
near_center :: proc(n: H_Node, dir: Swipe_Dir, w, h: i32) -> bool {
	cx, cy := w / 2, h / 2
	ex, ey := n.left + (n.right - n.left) / 2, n.top + (n.bottom - n.top) / 2
	margin := h / 5 if dir == .Up || dir == .Down else w / 5
	switch dir {
	case .Right: return ex > cx - margin
	case .Left:  return ex < cx + margin
	case .Up:    return ey < cy + margin
	case .Down:  return ey > cy - margin
	}
	return false
}

// "x, y" pixels or "x%, y%" of the screen.
@(private = "file")
parse_point :: proc(p: string, w, h: i32) -> (x, y: i32, ok: bool) {
	a, _, b := strings.partition(p, ",")
	pct := strings.contains(p, "%")
	xa, ok1 := strconv.parse_int(strings.trim_space(strings.trim_suffix(strings.trim_space(a), "%")))
	yb, ok2 := strconv.parse_int(strings.trim_space(strings.trim_suffix(strings.trim_space(b), "%")))
	if !ok1 || !ok2 do return
	if pct {
		if xa < 0 || xa > 100 || yb < 0 || yb > 100 do return
		return w * i32(xa) / 100, h * i32(yb) / 100, true
	}
	return i32(xa), i32(yb), true
}

// calculateElementRelativePoint: "x%, y%" of the element, or pixels inside it.
@(private = "file")
relative_point :: proc(p: string, n: H_Node) -> (x, y: i32, ok: bool) {
	bw, bh := n.right - n.left, n.bottom - n.top
	if strings.contains(p, "%") {
		px, py, pok := parse_point(p, 100, 100)
		if !pok do return
		return n.left + bw * px / 100, n.top + bh * py / 100, true
	}
	px, py, pok := parse_point(p, 0, 0)
	if !pok || px < 0 || py < 0 || px >= bw || py >= bh do return
	return n.left + px, n.top + py, true
}

@(private = "file")
parse_timeout :: proc(r: ^Runner, raw: string) -> (ms: i64, err: Err) {
	s := eval(r, raw) or_return
	clean, _ := strings.replace_all(strings.trim_space(s), "_", "", context.temp_allocator)
	v, ok := strconv.parse_i64(clean)
	if !ok do return 0, fmt.aprintf("invalid timeout `%s`: a number of milliseconds", s, allocator = r.alloc)
	return v, nil
}

// ---- env ------------------------------------------------------------------------------

push_scope :: proc(r: ^Runner) {
	m := make(map[string]string, 8, r.alloc)
	append(&r.env, m)
	r.env_gen += 1
}

@(private = "file")
pop_scope :: proc(r: ^Runner) {
	pop(&r.env)
	r.env_gen += 1
}

// DefineVariablesCommand: every value is evaluated first, then all are defined (a value
// does not see the keys before it in the same `env:`).
@(private = "file")
define_env :: proc(r: ^Runner, pairs: []Env_Pair) -> Err {
	if len(pairs) == 0 do return nil
	append(&r.evals, nil)
	defer pop(&r.evals)
	values := make([]string, len(pairs), context.temp_allocator)
	for p, k in pairs do values[k] = eval(r, p.value) or_return
	for p, k in pairs do r.env[len(r.env) - 1][p.key] = values[k]
	r.env_gen += 1
	return nil
}

// Each `${script}` is replaced by the script's value (JavaScript, see js.odin), an escaped
// `\${...}` stays as written without its backslash. A script runs to the last `}` before the
// next `$`; a blank one gives "".
eval :: proc(r: ^Runner, s: string) -> (out: string, err: Err) {
	if !strings.contains(s, "${") do return s, nil
	b := strings.builder_make(r.alloc)
	i := 0
	for {
		j := strings.index(s[i:], "${")
		if j < 0 do break
		at := i + j
		script, ok := script_at(s, at + 2)
		if !ok || (at > 0 && s[at - 1] == '\\') {
			strings.write_string(&b, s[i:at + 1])
			i = at + 1
			continue
		}
		strings.write_string(&b, s[i:at])
		if strings.trim_space(script) != "" do strings.write_string(&b, script_value(r, script) or_return)
		i = at + 2 + len(script) + 1
	}
	strings.write_string(&b, s[i:])
	done := strings.to_string(b)
	if !strings.contains(done, "\\${") do return done, nil

	// Then `\${...}` loses its backslash.
	b = strings.builder_make(r.alloc)
	i = 0
	for {
		j := strings.index(done[i:], "\\${")
		if j < 0 do break
		at := i + j
		script, ok := script_at(done, at + 3)
		if !ok {
			strings.write_string(&b, done[i:at + 1])
			i = at + 1
			continue
		}
		strings.write_string(&b, done[i:at])
		end := at + 3 + len(script) + 1
		strings.write_string(&b, done[at + 1:end])
		i = end
	}
	strings.write_string(&b, done[i:])
	return strings.to_string(b), nil
}

// `([^$]*)}` from `start`: up to the last `}` before the next `$`.
@(private = "file")
script_at :: proc(s: string, start: int) -> (script: string, ok: bool) {
	rest := s[start:]
	if d := strings.index_byte(rest, '$'); d >= 0 do rest = rest[:d]
	close := strings.last_index_byte(rest, '}')
	if close < 0 do return "", false
	return rest[:close], true
}

// A script's value, run once per command (see run_list).
@(private = "file")
script_value :: proc(r: ^Runner, script: string) -> (value: string, err: Err) {
	if len(r.evals) > 0 {
		if v, ok := r.evals[len(r.evals) - 1][script]; ok do return v, nil
	}
	value = js_run(r, script) or_return
	if len(r.evals) > 0 {
		top := &r.evals[len(r.evals) - 1]
		if top^ == nil do top^ = make(map[string]string, 4, r.alloc)
		top[strings.clone(script, r.alloc)] = value
	}
	return value, nil
}

// ---- device ---------------------------------------------------------------------------

// How long hideKeyboard waits for the keyboard to go after its BACK (Android), and then for the
// app to start taking it in; with none up, for one coming to a focused field.
KEYBOARD_GONE_MS :: 1500
KEYBOARD_GONE_SETTLE_MS :: 300
KEYBOARD_COME_MS :: 1500

// How long read_screen reads again a screen whose app does not answer (Android).
STALLED_READ_MAX_MS :: 60_000

// Reads every window into r.h and applies the bounds filter.
read_screen :: proc(r: ^Runner) -> bool {
	after_settle := r.settled_unread
	r.settled_unread = false
	if !read_screen_once(r) do return false
	// Android: an app whose UI thread is blocked (hanging, or a device starved of memory) does
	// not answer the read's calls, and the agent stops at the first, 5 s on: that window is in
	// the read in part. Read again until the app answers, up to STALLED_READ_MAX_MS, rather
	// than act on part of a screen (the agent used to wait 5 s a node: one read took 355 s).
	if r.h.stalled {
		t := time.tick_now()
		note(r, "the app did not answer the read (its UI thread is blocked): reading again until it does")
		for r.h.stalled && time.tick_since(t) < STALLED_READ_MAX_MS * time.Millisecond {
			if !read_screen_once(r) do return false
		}
		if r.h.stalled {
			note(r, "the app has not answered for %.0f s: going on with the part of the screen read", us(t) / 1e6)
		} else {
			note(r, "the app answered again after %.0f ms", us(t) / 1000)
		}
	}
	// Android, React Native: the first read after a settle, much slower than reads have been,
	// was served by a main thread at work again. JavaScript can pause between the steps of a
	// navigation, the settle ending in such a pause, then send the next one: the read shows the
	// next screen while the closing one still takes the touches (issues #19 and #20, reads of
	// 418-821 ms where they took ~45). So settle again, and read again, once.
	if after_settle && r.dev.platform == .Android && r.react_native {
		if slow, ms, usual := slow_read(r); slow {
			note(r, "a slow read after the settle (%.0f ms, against %.0f ms): the app is still at work, settling again", ms, usual)
			if settle(r, no_change_ms = 0) != nil do return false
			r.settled_unread = false
			if !read_screen_once(r) do return false
		}
	}
	// On iOS the notification alert is answered on hierarchy reads.
	if r.dev.platform == .IOS && r.notifications != "" {
		tapped, ok := answer_notification_alert(r)
		if !ok do return false
		if tapped {
			if settle(r) != nil do return false
			return read_screen_once(r)
		}
	}
	// On Android a system error dialog is answered on hierarchy reads (answer_error_dialog):
	// a few, as another can be queued behind the first.
	if r.dev.platform == .Android {
		for _ in 0 ..< MAX_ERROR_DIALOGS {
			tapped, ok := answer_error_dialog(r)
			if !ok do return false
			if !tapped do break
			if settle(r) != nil do return false
			if !read_screen_once(r) do return false
		}
	}
	r.read_call, r.read_at = r.c.calls, time.tick_now() // answer_error_dialog's calls tapped nothing
	return true
}

// The screen's hash (as read_screen_once makes it) without the keyboard's window: the one
// holding the input method's input area (android:id/inputArea), whatever the keyboard app.
@(private = "file")
app_hash :: proc(r: ^Runner) -> u64 {
	hash: u64 = 14695981039346656037
	for root, i in r.h.roots {
		end := r.h.roots[i + 1] if i + 1 < len(r.h.roots) else len(r.h.nodes)
		if keyboard_window(r, root, end) do continue
		for k in root ..< end {
			n := r.h.nodes[k]
			if .Restless not_in n.flags do for v in ([]i32{n.left, n.top, n.right, n.bottom}) do hash = (hash ~ u64(u32(v))) * 1099511628211
			for c in transmute([]u8)n.text do hash = (hash ~ u64(c)) * 1099511628211
		}
	}
	return hash
}

@(private = "file")
read_screen_once :: proc(r: ^Runner) -> bool {
	virtual.arena_free_all(&r.screen_arena)
	alloc := virtual.arena_allocator(&r.screen_arena)
	t := time.tick_now()
	body, _, ok := call(r.c, []byte{u8(Op.Screen)})
	if !ok do return false
	rd := Reader {
		b  = body,
		ok = true,
	}
	count := int(rd_u32(&rd))
	// The previous read's arrays lived in the arena just reset: start new ones.
	r.h.nodes = make([dynamic]H_Node, 0, count, alloc)
	r.h.roots = make([dynamic]int, 0, 8, alloc)
	r.h.order = make([dynamic]int, 0, count, alloc)
	stack := make([dynamic]int, 0, 64, alloc) // ancestors by depth
	hash: u64 = 14695981039346656037
	content: u64 = 14695981039346656037
	r.marks, r.prev_marks = r.prev_marks, r.marks
	slice.sort(r.prev_marks[:])
	if r.marks.allocator.procedure == nil do r.marks.allocator = r.alloc
	clear(&r.marks)
	for k in 0 ..< count {
		n: H_Node
		n.depth = rd_u16(&rd)
		n.left, n.top, n.right, n.bottom = rd_i32(&rd), rd_i32(&rd), rd_i32(&rd), rd_i32(&rd)
		n.flags = transmute(Flags)rd_u8(&rd)
		n.text, n.desc, n.id, n.class = rd_str(&rd, alloc), rd_str(&rd, alloc), rd_str(&rd, alloc), rd_str(&rd, alloc)
		n.hint, n.error = rd_str(&rd, alloc), rd_str(&rd, alloc)
		n.drawing = rd_u16(&rd)
		if !rd.ok do return false
		n.children.allocator = alloc
		d := int(n.depth)
		resize(&stack, d)
		n.parent = stack[d - 1] if d > 0 else -1
		append(&r.h.nodes, n)
		if d == 0 do append(&r.h.roots, k)
		append(&stack, k)
		if .Restless not_in n.flags do for v in ([]i32{n.left, n.top, n.right, n.bottom}) do hash = (hash ~ u64(u32(v))) * 1099511628211
		for c in transmute([]u8)n.text do hash = (hash ~ u64(c)) * 1099511628211
		mark: u64 = 14695981039346656037
		for v in ([]i32{n.left, n.top, n.right, n.bottom, i32(n.depth)}) do mark = (mark ~ u64(u32(v))) * 1099511628211
		for s in ([]string{n.class, n.text, n.desc, n.id}) {
			for c in transmute([]u8)s {
				mark = (mark ~ u64(c)) * 1099511628211
				content = (content ~ u64(c)) * 1099511628211
			}
			mark = (mark ~ 0xff) * 1099511628211
			content = (content ~ 0xff) * 1099511628211
		}
		content = (content ~ u64(transmute(u8)(n.flags - {.Restless}))) * 1099511628211
		append(&r.marks, mark)
	}
	r.h.hash = hash
	r.h.app_hash = app_hash(r)
	r.h.content = content
	// A byte after the nodes. iOS: 1 when the screen differs from where the last settle ended.
	// Android: 1 when a window's app did not answer the read (read_screen).
	flag := rd.off < len(rd.b) && rd_u8(&rd) == 1
	r.h.unsettled = flag && r.dev.platform != .Android
	r.h.stalled = flag && r.dev.platform == .Android
	// Display size: the extent of the window roots, in the current orientation (it changes
	// with setOrientation). Android: the display's own, turned as the roots are. A dialog's
	// window ends above the screen's bottom, and the read leaves out the app's behind it (touches
	// cannot reach it): the size came out as the dialog's, and a scroll made as it closed
	// dragged from the middle of that, wherever that fell on the app's screen once it had gone
	// (issue #25).
	w, h: i32
	for i in r.h.roots {
		w = max(w, r.h.nodes[i].right)
		h = max(h, r.h.nodes[i].bottom)
	}
	if r.dev.platform == .Android && w > 0 && h > 0 {
		short, long := android_display(r)
		if short > 0 && w > h do w, h = long, short
		else if short > 0 do w, h = short, long
	}
	if w > 0 && h > 0 do r.w, r.h_px = w, h
	if r.dev.platform == .IOS do adopt_list_content(r)
	if r.dev.platform != .Android do clip_to_scroll_views(r)
	// filterOutOfBounds: drop nodes less than 10% on screen whose children are all dropped.
	w, h = r.w, r.h_px
	if w == 0 || h == 0 do w, h = max(i32), max(i32) // display size not known yet
	#reverse for &n, k in r.h.nodes {
		if !n.kept do n.kept = visible_pct(n, w, h) >= 0.1 || synthetic_option(r, n)
		if n.kept && n.parent >= 0 do r.h.nodes[n.parent].kept = true
		_ = k
	}
	any_kept := false
	for &n in r.h.nodes do any_kept ||= n.kept
	if !any_kept do for &n in r.h.nodes do n.kept = true
	for &n, k in r.h.nodes do if n.kept && n.parent >= 0 do append(&r.h.nodes[n.parent].children, k)
	for root in r.h.roots do if r.h.nodes[root].kept do append(&r.h.order, ..subtree(r, root))
	r.read_ms_recent[int(r.reads) % len(r.read_ms_recent)] = us(t) / 1000
	r.reads += 1
	r.read_ms_total += us(t) / 1000
	if r.debug {
		first := ""
		for i in r.h.order do if r.h.nodes[i].text != "" { first = r.h.nodes[i].text; break }
		fmt.printf("      [read %.0f ms: %d nodes, %d roots, root0=%v first text %q%s]\n", us(t) / 1000, len(r.h.nodes), len(r.h.roots), r.h.nodes[r.h.roots[0]].class if len(r.h.roots) > 0 else "-", first,
			", in part: the app did not answer" if r.h.stalled else "")
	}
	trace_read(r, us(t) / 1000)
	r.read_call, r.read_at = r.c.calls, time.tick_now()
	return true
}

// iOS, Flutter: a node with children is a container holding the node itself, then its
// children, so a list is a scroll view with nothing in it, followed by its rows, side by side
// (rows scrolled away with no frame). Each check that looks for the list a row is in (where to
// drag, what clips it, whether a drag moved it) found none. Such a scroll view, its container's
// first child, gets the siblings after it as its children when each lies inside its frame (or
// has none): a toolbar after an empty UIKit scroll view does not.
@(private = "file")
adopt_list_content :: proc(r: ^Runner) {
	nodes := r.h.nodes[:]
	for k in 0 ..< len(nodes) {
		n := nodes[k]
		switch n.class {
		case "ScrollView", "Table", "CollectionView":
		case: continue
		}
		p := n.parent
		if p < 0 || k != p + 1 || (k + 1 < len(nodes) && nodes[k + 1].depth > n.depth) do continue
		end := k + 1
		for end < len(nodes) && nodes[end].depth > nodes[p].depth do end += 1
		if end == k + 1 do continue
		inside := true
		for j in k + 1 ..< end do if nodes[j].parent == p {
			s := nodes[j]
			if s.right <= s.left || s.bottom <= s.top do continue
			if s.left < n.left - 1 || s.top < n.top - 1 || s.right > n.right + 1 || s.bottom > n.bottom + 1 {
				inside = false
				break
			}
		}
		if !inside do continue
		for j in k + 1 ..< end {
			nodes[j].depth += 1
			if nodes[j].parent == p do nodes[j].parent = k
		}
	}
}

// The last read took over SLOW_READ_MIN_MS and SLOW_READ_FACTOR times the median of the reads
// before it (5 at least).
SLOW_READ_MIN_MS :: 150
SLOW_READ_FACTOR :: 4

@(private = "file")
slow_read :: proc(r: ^Runner) -> (slow: bool, ms, usual: f64) {
	n := int(r.reads)
	if n < 6 do return false, 0, 0
	k := len(r.read_ms_recent)
	ms = r.read_ms_recent[(n - 1) % k]
	before: [dynamic]f64
	before.allocator = context.temp_allocator
	for i in 2 ..= min(n, k) do append(&before, r.read_ms_recent[(n - i) % k])
	slice.sort(before[:])
	usual = before[len(before) / 2]
	return ms > SLOW_READ_MIN_MS && ms > SLOW_READ_FACTOR * usual, ms, usual
}

// The screen as last read is still current: nothing asked of the agent since (no action, no
// settle) and read under SCREEN_CURRENT_MS ago, as after a tap's read of the screen it settled
// on. The next lookup and the session's answer take it instead of reading again: on iOS a
// read that is not the settle's last snapshot costs ~200 ms on a busy screen.
SCREEN_CURRENT_MS :: 300

screen_current :: proc(r: ^Runner) -> bool {
	return r.read_call == r.c.calls && time.tick_since(r.read_at) < SCREEN_CURRENT_MS * time.Millisecond
}

// On a screen that changed after the last settle (Hierarchy.unsettled), whether element `el`
// takes a tap at once: nothing on it is new since the read before (no node there with another
// frame, kind or text). A popup coming up over it, a screen sliding in, the element itself
// moving or changing: all are on it, and settled first. A change elsewhere is not waited for
// (a banner growing in a feed while the tab bar is tapped: 1.2 s).
untouched :: proc(r: ^Runner, el: int) -> bool {
	if len(r.prev_marks) == 0 || len(r.marks) != len(r.h.nodes) do return false
	t := r.h.nodes[el]
	for k in r.h.order {
		if _, old := slice.binary_search(r.prev_marks[:], r.marks[k]); old do continue
		n := r.h.nodes[k]
		if n.left < t.right && n.right > t.left && n.top < t.bottom && n.bottom > t.top do return false
	}
	return true
}

// ---- trace ----------------------------------------------------------------------------

// What SPEEDRUN_DEBUG prints, kept without it for a failed flow's logs/debug.log (a zip of the
// debug output is what a user sends): each command as it starts and ends, where each tap
// lands and what is there, settles, and the screen whenever what it says changes. The last
// TRACE_LINES lines, each stamped with the local time, as the agent's NSLog lines are.
TRACE_LINES :: 1500
TRACE_LINE_MAX :: 2000 // bytes

Trace :: struct {
	lines:        [dynamic]string, // on the heap; a ring once full
	next:         int, // once full, the oldest line
	same_reads:   int, // reads since the last read line, not in it
	read_content: u64, // Hierarchy.content of the last read line
	read_shape:   u64, // and its shape (trace_read)
	read_at:      time.Tick, // when it was written
	read_texts:   map[string]bool, // what the screen said then (on the heap)
}

// After an action, every change of the screen goes in the trace for this long: an error or a
// toast the app shows for a moment, then a screen it goes back to.
TRACE_EVERY_READ_AFTER_ACTION :: 2 * time.Second

// A line of SPEEDRUN_DEBUG's output: printed with it, and kept in the trace.
note :: proc(r: ^Runner, format: string, args: ..any) {
	line := fmt.tprintf(format, ..args)
	if r.debug do fmt.printf("      [%s]\n", line)
	trace_keep(r, line)
}

// Keeps a line in the trace, not printed.
trace_keep :: proc(r: ^Runner, line: string) {
	heap := runtime.heap_allocator()
	ms := time.to_unix_nanoseconds(time.now()) / 1_000_000
	_, _, _, hh, mm, ss := local_time(ms)
	stamped := fmt.aprintf("%02d:%02d:%02d.%03d %s", hh, mm, ss, ms % 1000, clipped(line, TRACE_LINE_MAX), allocator = heap)
	t := &r.trace
	if t.lines.allocator.procedure == nil do t.lines.allocator = heap
	if len(t.lines) < TRACE_LINES {
		append(&t.lines, stamped)
	} else {
		delete(t.lines[t.next], heap)
		t.lines[t.next] = stamped
		t.next = (t.next + 1) % TRACE_LINES
	}
}

// A read, in the trace when what the screen says (its texts, kinds, ids) changed: with its
// first texts, the others it did not say at the last read line (`new:`, wherever they are on
// the screen), and how many reads since that line. A lookup waiting a minute on an unchanged
// screen is then one line, not a thousand. A change of texts alone (a clock, a price, a
// counter) is written once a second at most, except in the 2 s after an action
// (TRACE_EVERY_READ_AFTER_ACTION); a change of shape (the elements, their kinds and ids: a
// screen or a popup coming) at once.
trace_read :: proc(r: ^Runner, ms: f64) {
	t := &r.trace
	shape: u64 = 14695981039346656037
	for n in r.h.nodes {
		for s in ([]string{n.class, n.id}) {
			for c in transmute([]u8)s do shape = (shape ~ u64(c)) * 1099511628211
			shape = (shape ~ 0xff) * 1099511628211
		}
	}
	throttled := shape == t.read_shape && time.tick_since(t.read_at) < time.Second && time.tick_since(r.last_interaction) >= TRACE_EVERY_READ_AFTER_ACTION
	if len(t.lines) > 0 && !r.h.stalled && (r.h.content == t.read_content || throttled) {
		t.same_reads += 1
		return
	}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "read %.0f ms: %d nodes", ms, len(r.h.nodes))
	if r.h.stalled do fmt.sbprintf(&b, ", in part: the app did not answer")
	if t.same_reads > 0 do fmt.sbprintf(&b, " (%d reads since the last read line)", t.same_reads)
	shown := 0
	first := make(map[string]bool, 10, context.temp_allocator)
	for i in r.h.order {
		n := r.h.nodes[i]
		label := n.text if n.text != "" else n.desc
		if label == "" do continue
		fmt.sbprintf(&b, "%s%q", " | " if shown > 0 else "; texts: ", clipped(label, 60))
		first[label] = true
		shown += 1
		if shown == 10 do break
	}
	if shown == 0 do strings.write_string(&b, "; no text")
	heap := runtime.heap_allocator()
	texts := make(map[string]bool, 64, heap)
	added := 0
	for i in r.h.order {
		n := r.h.nodes[i]
		label := n.text if n.text != "" else n.desc
		if label == "" || label in texts do continue
		texts[strings.clone(label, heap)] = true
		if t.read_texts == nil || label in t.read_texts || label in first || added == 10 do continue
		fmt.sbprintf(&b, "%s%q", " | " if added > 0 else "; new: ", clipped(label, 60))
		added += 1
	}
	for k in t.read_texts do delete(k, heap)
	delete(t.read_texts)
	t.read_texts = texts
	trace_keep(r, strings.to_string(b))
	t.read_content, t.read_shape, t.read_at, t.same_reads = r.h.content, shape, time.tick_now(), 0
}

// The trace, oldest line first, after a last line for the reads that said the same since the
// last read line.
trace_text :: proc(r: ^Runner, alloc := context.temp_allocator) -> string {
	t := &r.trace
	if t.same_reads > 0 do trace_keep(r, fmt.tprintf("%d more reads since the last read line", t.same_reads))
	t.same_reads = 0
	b := strings.builder_make(alloc)
	for k in 0 ..< len(t.lines) {
		strings.write_string(&b, t.lines[(t.next + k) % len(t.lines)])
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

// The first `n` bytes of `s` at most, cut between characters.
@(private = "file")
clipped :: proc(s: string, n: int) -> string {
	cut := min(len(s), n)
	for cut < len(s) && cut > 0 && s[cut] & 0xC0 == 0x80 do cut -= 1
	return s[:cut]
}

trace_free :: proc(r: ^Runner) {
	for line in r.trace.lines do delete(line, runtime.heap_allocator())
	delete(r.trace.lines)
	for k in r.trace.read_texts do delete(k, runtime.heap_allocator())
	delete(r.trace.read_texts)
	r.trace = {}
}

// How long a step of a command took (since `t`, which moves to now; note).
debug_step :: proc(r: ^Runner, what: string, t: ^time.Tick) {
	note(r, "%s %.0f ms", what, us(t^) / 1000)
	t^ = time.tick_now()
}

shell :: proc(r: ^Runner, format: string, args: ..any) -> string {
	t := time.tick_now()
	out, _ := op_shell(r.c, fmt.tprintf(format, ..args), r.alloc)
	note(r, "shell %.0f ms: %s -> %d bytes", us(t) / 1000, fmt.tprintf(format, ..args), len(out))
	return out
}

// Android openLink, as Maestro runs it: `am start -a android.intent.action.VIEW -d "<link>"`
// through the device's shell, the link inside double quotes and not escaped (issue #29). A link
// with a space stays one argument, and a flow can end the quotes to add `am start` arguments
// (`<link>" -f 0x10008000 -d "<link>`: intent flags, which openLink has no field for), as on
// Maestro; `$`, a backquote and `\` are the shell's there too. The agent's shell splits on
// spaces and runs no shell, so a link with none of those characters goes through it, as fast as
// any other command and with the same result; any other through adb's shell.
android_open_link :: proc(r: ^Runner, link, browser: string) {
	START :: "am start -a android.intent.action.VIEW -d "
	if !strings.contains_any(link, " \"$`\\") {
		_ = shell(r, "%s%s %s", START, link, browser)
		return
	}
	cmd := fmt.tprintf(`%s"%s" %s`, START, link, browser)
	t := time.tick_now()
	out, _ := adb("shell", cmd)
	note(r, "adb shell %.0f ms: %s -> %d bytes", us(t) / 1000, cmd, len(out))
}

// Android: the display's short and long sides, from `wm size` (its override size, when one is
// set), read once a run; 0, 0 when it cannot be read.
android_display :: proc(r: ^Runner) -> (short, long: i32) {
	if r.display == {} {
		r.display = {-1, -1}
		for l in strings.split_lines(shell(r, "wm size"), context.temp_allocator) {
			_, _, size := strings.partition(l, "size: ")
			ws, _, hs := strings.partition(strings.trim_space(size), "x")
			a, aok := strconv.parse_int(ws)
			b, bok := strconv.parse_int(hs)
			if aok && bok && a > 0 && b > 0 do r.display = {i32(min(a, b)), i32(max(a, b))} // an override comes last
		}
	}
	if r.display[0] <= 0 do return 0, 0
	return r.display[0], r.display[1]
}

// LaunchAppCommand: the package's launcher activity (cached). With two launcher activities (a
// debug build's LeakCanary adds one), resolve-activity answers the system's chooser (issue #24):
// then the activity Android's getLaunchIntentForPackage picks, the package's front door, as
// flows expect: its INFO activity, else its first launcher activity.
launcher :: proc(r: ^Runner, app: string) -> (comp: string, err: Err) {
	if c, ok := r.launchers[app]; ok do return c, nil
	out := shell(r, "cmd package resolve-activity --brief -c android.intent.category.LAUNCHER %s", app)
	lines := strings.split_lines(strings.trim_space(out), r.alloc)
	last := strings.trim_space(lines[len(lines) - 1]) if len(lines) > 0 else ""
	if !strings.contains(last, "/") {
		return "", fmt.aprintf("No launcher intent found for package %s (is it installed?)", app, allocator = r.alloc)
	}
	if !strings.has_prefix(last, strings.concatenate({app, "/"}, context.temp_allocator)) {
		front: string
		for category in ([]string{"INFO", "LAUNCHER"}) {
			found := shell(r, "cmd package query-activities --components -a android.intent.action.MAIN -c android.intent.category.%s %s", category, app)
			for l in strings.split_lines(found, context.temp_allocator) {
				c := strings.trim_space(l)
				if strings.has_prefix(c, app) && strings.has_prefix(c[len(app):], "/") {
					front = c
					break
				}
			}
			if front != "" do break
		}
		if front == "" do return "", fmt.aprintf("No launcher activity of %s found: the system resolves its launcher intent to %s", app, last, allocator = r.alloc)
		note(r, "%s has several launcher activities: launching %s", app, front)
		last = strings.clone(front, r.alloc)
	}
	r.launchers[app] = last
	return last, nil
}

@(private = "file")
abs :: proc(v: int) -> int {
	return v if v >= 0 else -v
}

_ :: math
