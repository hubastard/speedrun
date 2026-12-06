// The JavaScript world flows' scripts run in, on QuickJS-ng. engine.c
// evaluates this file once per flow and calls the function it evaluates to with the natives
// (log, http, platform); host/js.odin then drives the object it returns.
//
// What scripts see:
// - undeclared names are `undefined`, not a ReferenceError (`${NAME || 'default'}`);
// - env variables as global strings, set again before every script; globals a script
//   creates are gone at the next one (only `output` and `maestro` carry state);
// - each script runs in its own function scope, strict, its value being the last
//   expression's (`(function(){ return eval(script) })()`);
// - `output`, `maestro.platform`, `maestro.copiedText`, `json()`, `relativePoint()`,
//   `http.get/post/put/delete/request` (synchronous; through curl, see js.odin) and
//   `console.log`, whose lines show under the command.
// - `faker`, as Java's Datafaker: its common providers (see below).
// - `Intl.DateTimeFormat` and Date's toLocaleString, toLocaleDateString and toLocaleTimeString,
//   time zones included, as ICU formats them (see below).
(function (natives) {
	'use strict'
	const g = globalThis
	// Bindings never removed between scripts.
	const PERMANENT = new Set(['http', 'faker', 'output', 'maestro', 'json', 'relativePoint'])

	// The value `${...}` takes: a string as it is,
	// anything else in its display form (`[1, 2]`, `{a: 1, b: "x"}`).
	function show(v, depth) {
		try {
			switch (typeof v) {
			case 'string':
				return depth > 0 ? JSON.stringify(v) : v
			case 'undefined':
				return 'undefined'
			case 'function':
				return 'function ' + (v.name || '') + '() { [code] }'
			case 'object':
				if (v === null) return 'null'
				if (Array.isArray(v)) {
					if (depth > 2) return 'Array(' + v.length + ')'
					return '[' + v.map(x => show(x, depth + 1)).join(', ') + ']'
				}
				if (v instanceof Date || v instanceof Error || v instanceof RegExp) return String(v)
				if (depth > 2) return '{...}'
				return '{' + Object.keys(v).map(k => k + ': ' + show(v[k], depth + 1)).join(', ') + '}'
			default:
				return String(v)
			}
		} catch (e) {
			return String(v)
		}
	}

	Object.setPrototypeOf(g, new Proxy(Object.prototype, {
		has() {
			return true
		},
	}))

	g.json = function json(text) {
		return JSON.parse(text)
	}
	g.relativePoint = function relativePoint(x, y) {
		return Math.ceil(x * 100) + '%,' + Math.ceil(y * 100) + '%'
	}
	g.output = {}
	const maestro = { platform: natives.platform }
	g.maestro = maestro

	// A request with okhttp's rules: only a string `body` is sent, GET and
	// HEAD take none, POST/PUT/PATCH need one; `multipartForm` values are text parts, or
	// files with `{filePath, mediaType}` (relative to the running script).
	function request(method, url, params) {
		params = params && typeof params === 'object' ? params : {}
		const body = typeof params.body === 'string' ? params.body : undefined
		const form = params.multipartForm && typeof params.multipartForm === 'object' ? params.multipartForm : undefined
		const headers = []
		if (params.headers && typeof params.headers === 'object') {
			for (const k of Object.keys(params.headers)) headers.push([k, String(params.headers[k])])
		}
		const parts = []
		if (form) {
			for (const k of Object.keys(form)) {
				const v = form[k]
				if (v && typeof v === 'object' && v.filePath != null) {
					parts.push({ name: k, file: String(v.filePath), type: v.mediaType == null ? '' : String(v.mediaType) })
				} else {
					parts.push({ name: k, value: v !== null && typeof v === 'object' ? JSON.stringify(v) : String(v) })
				}
			}
		}
		const hasBody = body !== undefined || form !== undefined
		if (!hasBody && ['POST', 'PUT', 'PATCH', 'PROPPATCH', 'REPORT'].includes(method)) {
			throw new Error('method ' + method + ' must have a request body.')
		}
		if (hasBody && (method === 'GET' || method === 'HEAD')) {
			throw new Error('method ' + method + ' must not have a request body.')
		}
		const reply = JSON.parse(natives.http(JSON.stringify({
			method, url: String(url), headers, has_body: body !== undefined, body: body || '', form: form !== undefined, parts,
		})))
		if (reply.error) throw new Error(reply.error)
		return { ok: reply.status >= 200 && reply.status < 300, status: reply.status, body: reply.body, headers: reply.headers }
	}
	g.http = {
		get: (url, params) => request('GET', url, params),
		post: (url, params) => request('POST', url, params),
		put: (url, params) => request('PUT', url, params),
		delete: (url, params) => request('DELETE', url, params),
		request: (url, params) => request(params && typeof params.method === 'string' ? params.method : 'GET', url, params),
	}

	// Datafaker (`faker` and inputRandom*): the providers flows use, with
	// Datafaker's English word lists (datafaker/data.json) and formats. Other providers
	// and methods are an error naming the call.
	let fakerText = ''
	let fakerData = null
	const data = () => fakerData || (fakerData = JSON.parse(fakerText))
	const int = n => Math.floor(Math.random() * n)
	const pick = list => list[int(list.length)]
	const digit = () => String(int(10))
	// '#': a digit, 'Ø': a digit but 0.
	const numerify = f => f.replace(/#/g, digit).replace(/Ø/g, () => String(1 + int(9)))
	const lower = s => s.toLowerCase().replace(/[^a-z0-9]/g, '')
	const cap = s => s.charAt(0).toUpperCase() + s.slice(1)
	const digits = n => { let s = String(1 + int(9)); while (s.length < n) s += digit(); return s }
	const letters = (n, set) => { let s = ''; for (let i = 0; i < n; i++) s += set.charAt(int(set.length)); return s }
	const LOWER = 'abcdefghijklmnopqrstuvwxyz'
	const firstName = () => pick(int(2) ? data().male_first_name : data().female_first_name)
	const lastName = () => pick(data().last_name)
	const fullName = () => {
		const n = int(6)
		if (n === 0) return pick(data().prefix) + ' ' + firstName() + ' ' + lastName()
		if (n === 1) return firstName() + ' ' + lastName() + ' ' + pick(data().suffix)
		return firstName() + ' ' + lastName()
	}
	const username = () => lower(firstName()) + '.' + lower(lastName())
	const cityName = () => {
		switch (int(4)) {
		case 0: return pick(data().city_prefix) + ' ' + firstName() + pick(data().city_suffix)
		case 1: return pick(data().city_prefix) + ' ' + firstName()
		case 2: return firstName() + pick(data().city_suffix)
		default: return lastName() + pick(data().city_suffix)
		}
	}
	const streetName = () => (int(2) ? firstName() : lastName()) + ' ' + pick(data().street_suffix)
	const streetAddress = () => numerify(pick(data().building_number)) + ' ' + streetName()
	const zipCode = () => numerify('#####')
	const domainWord = () => lower(lastName())
	const domainName = () => domainWord() + '.' + pick(data().domain_suffix)
	const word = () => pick(data().lorem)
	const words = n => Array.from({ length: n }, word)
	const sentence = (n, extra) => {
		const count = (n === undefined ? 3 : n) + int((extra === undefined ? 6 : extra) + 1)
		return cap(words(Math.max(count, 1)).join(' ')) + '.'
	}
	const paragraph = n => Array.from({ length: (n === undefined ? 3 : n) + int(4) }, () => sentence()).join(' ')
	const phone = () => '(' + String(2 + int(8)) + digit() + digit() + ') ' + String(2 + int(8)) + digit() + digit() + '-' + numerify('####')
	const between = (min, max) => (min === max ? min : min + int(max - min))
	const decimal = (min, max) => min + Math.random() * (max - min)
	const hex = n => letters(n, '0123456789abcdef')
	const uuid = () => hex(8) + '-' + hex(4) + '-4' + hex(3) + '-' + '89ab'.charAt(int(4)) + hex(3) + '-' + hex(12)
	const providers = {
		name: {
			firstName, lastName, fullName, name: fullName, username,
			nameWithMiddle: () => firstName() + ' ' + lastName() + ' ' + lastName(),
			prefix: () => pick(data().prefix), suffix: () => pick(data().suffix),
		},
		internet: {
			emailAddress: local => (local === undefined ? username() : String(local)) + '@' + pick(data().free_email),
			safeEmailAddress: local => (local === undefined ? username() : String(local)) + '@example.com',
			username, domainName, domainWord, domainSuffix: () => pick(data().domain_suffix),
			url: () => 'https://www.' + domainWord() + '-' + domainWord() + '.' + pick(data().domain_suffix) + '/',
			password: (min, max) => letters(between(min === undefined ? 8 : min, (max === undefined ? 16 : max) + 1), LOWER + '0123456789'),
			uuid,
			ipV4Address: () => [1 + int(254), int(256), int(256), 1 + int(254)].join('.'),
		},
		address: {
			city: cityName, cityName, country: () => pick(data().country), countryCode: () => pick(data().country_code),
			cityPrefix: () => pick(data().city_prefix), citySuffix: () => pick(data().city_suffix),
			streetName, streetAddress, streetSuffix: () => pick(data().street_suffix),
			buildingNumber: () => numerify(pick(data().building_number)),
			secondaryAddress: () => numerify(pick(data().secondary_address)),
			zipCode, postcode: zipCode, state: () => pick(data().state), stateAbbr: () => pick(data().state_abbr),
			fullAddress: () => streetAddress() + ', ' + cityName() + ', ' + pick(data().state_abbr) + ' ' + zipCode(),
			latitude: () => decimal(-90, 90).toFixed(8), longitude: () => decimal(-180, 180).toFixed(8),
		},
		number: {
			// Datafaker's randomNumber(n) has n digits; without n, up to 10.
			randomNumber: n => Number(n === undefined ? String(int(1e10)) : digits(Math.max(1, Math.min(18, n)))),
			randomDigit: () => int(10), randomDigitNotZero: () => 1 + int(9),
			numberBetween: (min, max) => between(Math.ceil(min), Math.floor(max)),
			digits: n => numerify('#'.repeat(n === undefined ? 1 : n)),
			randomDouble: (decimals, min, max) => Number(decimal(min, max).toFixed(decimals)),
			positive: () => 1 + int(2147483646), negative: () => -(1 + int(2147483647)),
		},
		lorem: {
			word, words: n => words(n === undefined ? 3 : n), sentence, paragraph,
			sentences: n => Array.from({ length: n === undefined ? 3 : n }, () => sentence()),
			paragraphs: n => Array.from({ length: n === undefined ? 3 : n }, () => paragraph()),
			characters: n => letters(n === undefined ? 255 : n, LOWER + '0123456789'),
		},
		text: {
			text: (min, max) => letters(max === undefined || typeof max !== 'number' ? (min === undefined ? 20 : min) : between(min, max + 1), LOWER),
		},
		phoneNumber: { cellPhone: phone, phoneNumber: phone, subscriberNumber: n => numerify('#'.repeat(n === undefined ? 4 : n)) },
		color: { name: () => pick(data().color), hex: () => '#' + hex(6).toUpperCase() },
		company: {
			name: () => {
				switch (int(3)) {
				case 0: return lastName() + ' ' + pick(data().company_suffix)
				case 1: return lastName() + '-' + lastName()
				default: return lastName() + ', ' + lastName() + ' and ' + lastName()
				}
			},
			suffix: () => pick(data().company_suffix), industry: () => pick(data().industry), profession: () => pick(data().profession),
		},
		bool: { bool: () => int(2) === 1 },
	}
	const unsupported = what => { throw new Error(what + ' is not supported by speedrun yet') }
	g.faker = new Proxy({}, {
		get(_, k) {
			if (typeof k === 'symbol') return undefined
			const methods = providers[k]
			if (!methods) unsupported('faker.' + k + '()')
			const provider = new Proxy(methods, {
				get(t, m) {
					if (typeof m === 'symbol' || Object.prototype.hasOwnProperty.call(t, m)) return t[m]
					unsupported('faker.' + k + '().' + m + '()')
				},
			})
			return () => provider
		},
	})
	// inputRandom*: InputRandomCommand.genRandomString.
	function random(spec) {
		const [kind, n] = spec.split(':')
		const length = Number(n)
		switch (kind) {
		case 'NUMBER': return String(providers.number.randomNumber(length))
		case 'TEXT_EMAIL_ADDRESS': return providers.internet.emailAddress()
		case 'TEXT_PERSON_NAME': return firstName() + ' ' + lastName()
		case 'TEXT_CITY_NAME': return cityName()
		case 'TEXT_COUNTRY_NAME': return providers.address.country()
		case 'TEXT_COLOR': return providers.color.name()
		default: return providers.text.text(length)
		}
	}

	const print = (...args) => natives.log(args.map(a => typeof a === 'string' ? a : show(a, 0)).join(' '))
	g.console = { log: print, info: print, warn: print, error: print, debug: print, trace: print }

	// Intl.DateTimeFormat, and Date's toLocaleString, toLocaleDateString and toLocaleTimeString
	// on it (issue #32). QuickJS-ng has no Intl, and its locale methods ignore their arguments:
	// `toLocaleString('en-US', { timeZone })` gave this machine's local time, hours off, with no
	// error. Formats as ICU 76 does: every option in en-US, numeric dates and
	// times in en-GB, en-CA and sv-SE, a narrow no-break space (U+202F) before AM and PM. Time
	// zones come from the system's tz database (natives.zone: TZif files, read with their POSIX
	// rule for the years after their last transition); this machine's zone is the C library's,
	// as Date's local time is. What it cannot format as ICU would (another locale, era,
	// dayPeriod, a long time zone name outside North America) is a RangeError that says so, never
	// a wrong date.
	const intl = (function () {
		const DAY = 86400
		const NNBSP = '\u202f' // before AM and PM
		const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday']
		const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October',
			'November', 'December']
		const unsupported = (what, note) =>
			new RangeError(what + ' is not supported in speedrun\'s Intl.DateTimeFormat' + (note ? ' (' + note + ')' : ''))
		// {year, month (0-11), day, weekday (0: Sunday), hour, minute, second, ms} of ms since the
		// epoch, read as UTC, for any time (beyond Date's range too): Howard Hinnant's civil_from_days.
		function civil(ms) {
			const days = Math.floor(ms / 86400000), rest = ms - days * 86400000
			const z = days + 719468, era = Math.floor(z / 146097), doe = z - era * 146097
			const yoe = Math.floor((doe - Math.floor(doe / 1460) + Math.floor(doe / 36524) - Math.floor(doe / 146096)) / 365)
			const doy = doe - (365 * yoe + Math.floor(yoe / 4) - Math.floor(yoe / 100)), mp = Math.floor((5 * doy + 2) / 153)
			const month = mp < 10 ? mp + 2 : mp - 10
			return { year: yoe + era * 400 + (month < 2 ? 1 : 0), month, day: doy - Math.floor((153 * mp + 2) / 5) + 1,
				weekday: ((days + 4) % 7 + 7) % 7, hour: Math.floor(rest / 3600000), minute: Math.floor(rest / 60000) % 60,
				second: Math.floor(rest / 1000) % 60, ms: rest % 1000 }
		}

		// ---- Time zones: name -> {name, fixed} (seconds east of UTC) or a parsed TZif file
		const UTC = { name: 'UTC', fixed: 0 }
		const UTC_NAMES = new Set(['UTC', 'UCT', 'GMT', 'GMT0', 'GMT+0', 'GMT-0', 'ZULU', 'UNIVERSAL', 'GREENWICH'])
		const zones = new Map(), byName = new Map() // by the name given, by the database's
		const daysFromCivil = (y, m, d) => Date.UTC(y, m - 1, d) / 86400000
		function tzif(buf) {
			const v = new DataView(buf)
			const header = o => ({ isut: v.getUint32(o + 20), isstd: v.getUint32(o + 24), leap: v.getUint32(o + 28),
				time: v.getUint32(o + 32), type: v.getUint32(o + 36), char: v.getUint32(o + 40) })
			let o = 0, h = header(0), size = 4
			if (v.getUint8(4) >= 0x32) { // version 2+: skip the 32-bit block for the 64-bit one
				o = 44 + h.time * 5 + h.type * 6 + h.char + h.leap * 8 + h.isstd + h.isut
				h = header(o)
				size = 8
			}
			let p = o + 44
			const times = [], index = [], types = []
			for (let i = 0; i < h.time; i++, p += size) times.push(size === 8 ? Number(v.getBigInt64(p)) : v.getInt32(p))
			for (let i = 0; i < h.time; i++) index.push(v.getUint8(p++))
			for (let i = 0; i < h.type; i++, p += 6) types.push({ off: v.getInt32(p), dst: v.getUint8(p + 4) !== 0, ai: v.getUint8(p + 5) })
			let chars = ''
			for (let i = 0; i < h.char; i++) chars += String.fromCharCode(v.getUint8(p++))
			for (const t of types) t.abbr = chars.slice(t.ai, chars.indexOf('\0', t.ai) < 0 ? undefined : chars.indexOf('\0', t.ai))
			p += h.leap * (size + 4) + h.isstd + h.isut
			let rule = null
			if (size === 8 && p < v.byteLength && v.getUint8(p) === 10) {
				let footer = ''
				for (let q = p + 1; q < v.byteLength && v.getUint8(q) !== 10; q++) footer += String.fromCharCode(v.getUint8(q))
				rule = posixRule(footer)
			}
			if (!types.length || index.some(i => i >= types.length)) return null
			return { times, index, types, rule }
		}
		// "EST5EDT,M3.2.0,M11.1.0" (POSIX TZ, with RFC 8536's hours beyond 24 and negative ones).
		function posixRule(s) {
			let i = 0
			const name = () => {
				if (s[i] === '<') {
					const j = s.indexOf('>', i)
					if (j < 0) return null
					const n = s.slice(i + 1, j)
					i = j + 1
					return n
				}
				const m = /^[A-Za-z]{3,}/.exec(s.slice(i))
				if (!m) return null
				i += m[0].length
				return m[0]
			}
			const time = () => {
				const m = /^([+-]?)(\d{1,3})(?::(\d{1,2}))?(?::(\d{1,2}))?/.exec(s.slice(i))
				if (!m) return null
				i += m[0].length
				const t = Number(m[2]) * 3600 + Number(m[3] || 0) * 60 + Number(m[4] || 0)
				return m[1] === '-' ? -t : t
			}
			const date = () => {
				let m, d
				if ((m = /^M(\d{1,2})\.(\d)\.(\d)/.exec(s.slice(i)))) d = { kind: 'M', month: +m[1], week: +m[2], day: +m[3] }
				else if ((m = /^J(\d{1,3})/.exec(s.slice(i)))) d = { kind: 'J', n: +m[1] }
				else if ((m = /^(\d{1,3})/.exec(s.slice(i)))) d = { kind: 'n', n: +m[1] }
				else return null
				i += m[0].length
				d.at = 7200
				if (s[i] === '/') {
					i++
					d.at = time()
					if (d.at === null) return null
				}
				return d
			}
			const std = name()
			const stdOffset = std === null ? null : time()
			if (stdOffset === null) return null
			const r = { std, stdOff: -stdOffset }
			if (i >= s.length) return r
			r.dst = name()
			if (r.dst === null) return null
			r.dstOff = r.stdOff + 3600
			if (s[i] !== ',' && i < s.length) {
				const t = time()
				if (t === null) return null
				r.dstOff = -t
			}
			if (s[i] !== ',') return null
			i++
			r.start = date()
			if (!r.start || s[i] !== ',') return null
			i++
			r.end = date()
			return r.end ? r : null
		}
		// The day (days since 1970-01-01) a rule's date falls on in year y.
		function ruleDay(d, y) {
			const jan1 = daysFromCivil(y, 1, 1)
			if (d.kind === 'J') { // 1-365, February 29th never counted
				const leap = y % 4 === 0 && (y % 100 !== 0 || y % 400 === 0)
				return jan1 + d.n - 1 + (leap && d.n >= 60 ? 1 : 0)
			}
			if (d.kind === 'n') return jan1 + d.n // 0-365, February 29th counted
			const first = daysFromCivil(y, d.month, 1)
			const weekday = ((first + 4) % 7 + 7) % 7 // 1970-01-01 was a Thursday
			let day = first + (d.day - weekday + 7) % 7 + (d.week - 1) * 7
			const next = daysFromCivil(y, d.month + 1, 1)
			while (day >= next) day -= 7 // week 5: the last one
			return day
		}
		function ruleAt(r, t) {
			if (!r.dst) return { off: r.stdOff, abbr: r.std, dst: false }
			const y = civil((t + r.stdOff) * 1000).year
			const start = ruleDay(r.start, y) * DAY + r.start.at - r.stdOff // given in standard time
			const end = ruleDay(r.end, y) * DAY + r.end.at - r.dstOff // given in daylight time
			const dst = start < end ? t >= start && t < end : !(t >= end && t < start)
			return dst ? { off: r.dstOff, abbr: r.dst, dst: true } : { off: r.stdOff, abbr: r.std, dst: false }
		}
		// {off, abbr, dst} at t (seconds since the epoch, UTC; ms: the same in milliseconds). This
		// machine's zone has the C library's offset, as Date's local time has it, and the abbreviation
		// of the database's zone it names when their offsets agree (named).
		function zoneAt(z, t, ms) {
			if (z.local) {
				const off = -new Date(ms).getTimezoneOffset() * 60
				const at = z.named && zoneAt(z.named, t, ms)
				return at && Math.trunc(at.off / 60) * 60 === off ? { off, abbr: at.abbr, dst: at.dst, named: true }
					: { off, abbr: '', dst: false, named: false }
			}
			if (z.fixed !== undefined) return { off: z.fixed, abbr: z.name === 'UTC' ? 'UTC' : '', dst: false }
			const n = z.times.length
			if (n === 0 || t >= z.times[n - 1]) {
				if (z.rule) return ruleAt(z.rule, t)
				return z.types[n === 0 ? 0 : z.index[n - 1]]
			}
			if (t < z.times[0]) return z.types[0]
			let lo = 0, hi = n - 1 // the last transition at or before t
			while (lo < hi) {
				const mid = (lo + hi + 1) >> 1
				if (z.times[mid] <= t) lo = mid
				else hi = mid - 1
			}
			return z.types[z.index[lo]]
		}
		// A zone by its name, in any case ("america/new_york"), as the database spells it; UTC's
		// names; offsets ("+05:30", "-0800", "+05"). null for no such zone; a RangeError when there
		// is no database to look in.
		function zone(name) {
			const key = String(name)
			if (zones.has(key)) return zones.get(key)
			let z = null
			const upper = key.toUpperCase()
			const m = /^([+-])(\d{2})(?::?(\d{2}))?$/.exec(key)
			if (UTC_NAMES.has(upper) || UTC_NAMES.has(upper.replace(/^ETC\//, ''))) {
				z = UTC
			} else if (m && Number(m[2]) <= 23 && Number(m[3] || 0) <= 59) {
				z = { name: m[1] + m[2] + ':' + (m[3] || '00'), fixed: (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 3600 + Number(m[3] || 0) * 60) }
			} else {
				const found = natives.zone(key)
				if (found && found.missing) {
					throw new RangeError('No time zone database in ' + found.missing + ' (for ' + key + '): install the tzdata ' +
						'package, or set TZDIR to a zoneinfo directory')
				}
				// The database's files that are no zones to ICU.
				if (found && !/^(posixrules|Factory|localtime|(posix|right)\/.*)$/.test(found.name)) {
					try {
						z = byName.get(found.name) || tzif(found.data)
					} catch (e) {} // a damaged file: no zone
					if (z) {
						z.name = found.name
						byName.set(found.name, z)
					}
				}
			}
			zones.set(key, z)
			return z
		}
		// "+05:30": an offset in seconds as a zone's name.
		const offsetName = off =>
			(off < 0 ? '-' : '+') + pad(Math.floor(Math.abs(off) / 3600), 2) + ':' + pad(Math.floor(Math.abs(off) / 60) % 60, 2)
		// This machine's zone: the C library's offsets (Date's local time), named by the database's
		// zone that TZ or /etc/localtime names. When they name none (a POSIX rule in TZ, a copy of a
		// zone's file), its name is UTC if it is UTC, else its standard offset, and its times are
		// named by their offsets.
		let local
		function localZone() {
			if (local) return local
			const name = natives.localZone()
			let named = null
			try {
				named = name ? zone(String(name).replace(/^(posix|right)\//, '')) : null
			} catch (e) {} // no database: the C library has none either
			let label = named && named.name
			if (!named) {
				const y = new Date().getFullYear()
				const jan = -new Date(y, 0, 1).getTimezoneOffset() * 60, jul = -new Date(y, 6, 1).getTimezoneOffset() * 60
				if (jan === 0 && jul === 0) named = UTC
				label = named ? 'UTC' : offsetName(Math.min(jan, jul))
			}
			local = { local: true, named, name: label }
			return local
		}

		// ---- Locales: what each formats (numeric dates and times only, but en-US). dm: a day and
		// month's order, separator and padding ('both': two digits each when their widths agree; 'sv':
		// the day's own, and the month's two only when both are '2-digit').
		const LOCALES = {
			'en-US': { hc: 'h12', ampm: ['AM', 'PM'], full: true },
			'en-GB': { hc: 'h23', ampm: ['am', 'pm'], order: 'dmy', sep: '/', join: ', ', looseHour: true, dm: ['d', '/', 'both'] },
			'en-CA': { hc: 'h12', ampm: ['a.m.', 'p.m.'], order: 'ymd', sep: '-', join: ', ', dm: ['m', '-', 'both'] },
			'sv-SE': { hc: 'h23', ampm: ['fm', 'em'], order: 'ymd', sep: '-', join: ' ', looseHour: true, decimal: ',', dm: ['d', '/', 'sv'],
				minus: '\u2212' },
		}
		// A tag's language and region -> the locale formatting it.
		const RESOLVES = { en: 'en-US', 'en-US': 'en-US', 'en-GB': 'en-GB', 'en-CA': 'en-CA', sv: 'sv-SE', 'sv-SE': 'sv-SE' }
		// The two-letter languages ICU has: a list of locales goes past one of them only when ICU
		// would too ("xx"); past "de" it would format German.
		const ICU_LANGUAGES = new Set(('af ak am ar as az be bg bh bm bn bo br bs ca ce cs cv cy da de dz ee el en eo es et eu ' +
			'fa ff fi fo fr fy ga gd gl gu gv ha he hi hr hu hy ia id ie ig ii in is it iw ja ji jv jw ka ki kk kl km kn ko ks ku kw ky ' +
			'lb lg ln lo lt lu lv mg mi mk ml mn mo mr ms mt my nb nd ne nl nn no oc om or os pa pl ps pt qu rm rn ro ru rw sa sc sd ' +
			'se sg sh si sk sl sn so sq sr st su sv sw ta te tg th ti tk tl tn to tr tt tw ug uk ur uz vi wo xh yi yo za zh zu').split(' '))
		// "en-us-u-hc-h23" -> {tag: "en-US-u-hc-h23", lang: "en", base: "en-US", ext: {hc: "h23"}}; a
		// RangeError for what is no language tag, as ICU's.
		function parseTag(tag) {
			if (typeof tag !== 'string' && (typeof tag !== 'object' || tag === null)) {
				throw new TypeError('String or Object expected in locales list, got ' + (tag === null ? 'null' : typeof tag))
			}
			const s = String(tag)
			if (!/^[a-z]{2,3}(-[a-z]{4})?(-([a-z]{2}|\d{3}))?(-([a-z\d]{5,8}|\d[a-z\d]{3}))*(-[a-wyz\d](-[a-z\d]{2,8})+)*(-x(-[a-z\d]{1,8})+)?$/i.test(s)) {
				throw new RangeError('Language tag is not well-formed: ' + s)
			}
			const parts = s.toLowerCase().split('-')
			const r = { lang: parts[0], ext: {} }
			let i = 1
			if (parts[i] && /^[a-z]{4}$/.test(parts[i])) r.script = parts[i] = parts[i][0].toUpperCase() + parts[i++].slice(1)
			if (parts[i] && /^([a-z]{2}|\d{3})$/.test(parts[i])) r.region = parts[i] = parts[i++].toUpperCase()
			r.base = r.lang + (r.region ? '-' + r.region : '')
			for (let u = parts.indexOf('u'); u > 0 && u + 2 < parts.length && parts[u + 1].length === 2; u += 2) {
				if (/^(ca|hc|nu)$/.test(parts[u + 1]) && !(parts[u + 1] in r.ext)) r.ext[parts[u + 1]] = parts[u + 2]
			}
			r.tag = parts.join('-')
			return r
		}
		// The locale ICU would pick from a list (the first it has, else its default, en-US); a
		// RangeError for one it has and this does not.
		function pickLocale(locales) {
			const list = (locales === undefined ? [] : typeof locales === 'string' ? [locales] : Array.from(Object(locales))).map(parseTag)
			for (const t of list) {
				if (RESOLVES[t.base] && !t.script) return t
				if (t.script || t.lang.length === 3 || ICU_LANGUAGES.has(t.lang)) {
					throw unsupported('The locale ' + t.tag, 'it formats en-US, en-GB, en-CA and sv-SE')
				}
			}
			return parseTag('en-US')
		}

		// ---- Options
		const FIELDS = [
			['weekday', ['narrow', 'short', 'long']], ['era', ['narrow', 'short', 'long']],
			['year', ['2-digit', 'numeric']], ['month', ['2-digit', 'numeric', 'narrow', 'short', 'long']],
			['day', ['2-digit', 'numeric']], ['dayPeriod', ['narrow', 'short', 'long']],
			['hour', ['2-digit', 'numeric']], ['minute', ['2-digit', 'numeric']], ['second', ['2-digit', 'numeric']],
			['fractionalSecondDigits', null],
			['timeZoneName', ['short', 'long', 'shortOffset', 'longOffset', 'shortGeneric', 'longGeneric']],
		]
		const STYLES = ['full', 'long', 'medium', 'short']
		const TEXT_MONTHS = new Set(['narrow', 'short', 'long'])
		const OFFSET_NAMES = new Set(['shortOffset', 'longOffset'])
		const DATE_STYLES = {
			full: { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' },
			long: { month: 'long', day: 'numeric', year: 'numeric' },
			medium: { month: 'short', day: 'numeric', year: 'numeric' },
			short: { month: 'numeric', day: 'numeric', year: '2-digit' },
		}
		const TIME_STYLES = {
			full: { hour: 'numeric', minute: '2-digit', second: '2-digit', timeZoneName: 'long' },
			long: { hour: 'numeric', minute: '2-digit', second: '2-digit', timeZoneName: 'short' },
			medium: { hour: 'numeric', minute: '2-digit', second: '2-digit' },
			short: { hour: 'numeric', minute: '2-digit' },
		}
		// The digits each numeric field is written with, as the pattern ICU picks for these options
		// has them: '2-digit' when padded. resolvedOptions says them for the hour, minute and second.
		function widths(o, L, hc, impliedSecond) {
			const w = {}
			const twelve = hc === 'h12' || hc === 'h11'
			if (o.hour) {
				let padded = o.hour === '2-digit' || !twelve
				if (padded && o.hour === 'numeric' && L.looseHour) {
					// A 24-hour hour pads, but in ICU's patterns for some minutes and seconds: "5:06" for
					// a 2-digit minute, "05:06:07" for a numeric second (fractionalSecondDigits' is), and
					// other cases at h24 and with an offset's name.
					const second = impliedSecond ? 'numeric' : o.second
					const numeric = o.minute === 'numeric' && second === 'numeric'
					if (o.timeZoneName === 'shortOffset') padded = !second || hc !== 'h24' && numeric
					else if (o.timeZoneName === 'longOffset') {
						padded = hc === 'h24' ? !second || numeric : !(o.minute === '2-digit' && second === '2-digit')
					}
					else if (hc === 'h24') padded = !o.minute || numeric
					else padded = !(o.minute === '2-digit' && second !== 'numeric')
				}
				w.hour = padded ? '2-digit' : 'numeric'
			}
			// A minute or second alone has no padding ("7"), but two digits after the hour or minute.
			if (o.minute) w.minute = o.hour || o.second ? '2-digit' : 'numeric'
			if (o.second) w.second = o.hour || o.minute ? '2-digit' : 'numeric'
			if (o.year) w.year = o.year
			if (o.month) w.month = o.month
			if (o.day) w.day = o.day
			if (!L.full && o.month && !TEXT_MONTHS.has(o.month)) {
				const both = o.month === o.day
				if (o.year && o.day) {
					if (both) w.month = w.day = '2-digit'
				} else if (o.day) { // day and month
					if (L.dm[2] === 'both' && both) w.month = w.day = '2-digit'
					if (L.dm[2] === 'sv') w.month = both && o.day === '2-digit' ? '2-digit' : 'numeric'
				} else if (o.year) {
					w.month = '2-digit'
				}
			}
			return w
		}
		const states = new WeakMap()
		// required: 'any', 'date' or 'time'; defaults: 'date', 'time' or 'all' (ECMA-402's
		// ToDateTimeOptions, as toLocaleString, toLocaleDateString and toLocaleTimeString use it).
		function create(self, locales, options, required, defaults) {
			const t = pickLocale(locales)
			const loc = RESOLVES[t.base], L = LOCALES[loc]
			options = options === undefined ? {} : Object(options)
			const get = (k, values) => {
				const v = options[k]
				if (v === undefined) return undefined
				const s = String(v)
				if (values && !values.includes(s)) {
					throw new RangeError('invalid option ' + s + ' found where only [' + values.join(', ') + '] is allowed')
				}
				return s
			}
			const calendar = get('calendar'), numbering = get('numberingSystem')
			const ca = calendar !== undefined ? calendar : t.ext.ca
			if (ca !== undefined && ca !== 'gregory') throw unsupported('The calendar ' + ca)
			const nu = numbering !== undefined ? numbering : t.ext.nu
			if (nu !== undefined && nu !== 'latn') throw unsupported('The numbering system ' + nu)
			const hour12 = options.hour12 === undefined ? undefined : Boolean(options.hour12)
			const hourCycle = get('hourCycle', ['h11', 'h12', 'h23', 'h24'])
			let z
			if (options.timeZone === undefined) {
				z = localZone()
			} else {
				z = zone(options.timeZone)
				if (!z) throw new RangeError('Invalid time zone ' + String(options.timeZone))
			}
			let o = {}
			for (const [k, values] of FIELDS) {
				if (k === 'fractionalSecondDigits') {
					if (options[k] === undefined) continue
					const n = Number(options[k])
					if (!(n >= 1 && n <= 3)) throw new RangeError('invalid value ' + n.toFixed(6) + ' found where only values between 1 and 3 are allowed')
					o[k] = Math.floor(n)
					continue
				}
				const v = get(k, values)
				if (v !== undefined) o[k] = v
			}
			const dateStyle = get('dateStyle', STYLES), timeStyle = get('timeStyle', STYLES)
			if (dateStyle || timeStyle) {
				if (Object.keys(o).length || required === 'date' && timeStyle || required === 'time' && dateStyle) {
					throw new TypeError('dateStyle and timeStyle options cannot be mixed with other date/time options')
				}
				o = Object.assign({}, DATE_STYLES[dateStyle], TIME_STYLES[timeStyle])
			} else {
				const has = keys => keys.some(k => o[k] !== undefined)
				let needDefaults = true
				if ((required === 'date' || required === 'any') && has(['weekday', 'year', 'month', 'day'])) needDefaults = false
				if ((required === 'time' || required === 'any') &&
					has(['dayPeriod', 'hour', 'minute', 'second', 'fractionalSecondDigits'])) needDefaults = false
				if (needDefaults && (defaults === 'date' || defaults === 'all')) o.year = o.month = o.day = 'numeric'
				if (needDefaults && (defaults === 'time' || defaults === 'all')) o.hour = o.minute = o.second = 'numeric'
			}
			if (o.era) throw unsupported('The option era')
			if (o.dayPeriod) throw unsupported('The option dayPeriod')
			if (o.timeZoneName && /Generic$/.test(o.timeZoneName)) throw unsupported('timeZoneName ' + o.timeZoneName)
			// Fields with a gap between them, which ICU writes as "2026 (day: 4)".
			if (o.year && o.day && !o.month) throw unsupported('A year and day without a month')
			if (o.hour && (o.second || o.fractionalSecondDigits) && !o.minute) {
				throw unsupported('An hour and ' + (o.second ? 'second' : 'fractionalSecondDigits') + ' without a minute')
			}
			if (o.second && o.fractionalSecondDigits === 1 && !o.minute && (o.weekday || o.year || o.month || o.day)) {
				throw unsupported('A date with a second and one fractionalSecondDigits but no minute')
			}
			const impliedSecond = Boolean(o.fractionalSecondDigits && o.minute && !o.second)
			if (impliedSecond) o.second = '2-digit' // ICU's pattern has them
			// hour12: true is h11 where the locale's cycle is h23 (en-GB, sv-SE: "0:30 am"), as ICU has it.
			let hc
			if (o.hour) {
				hc = hour12 === true ? L.hc === 'h23' ? 'h11' : 'h12' : hour12 === false ? 'h23' : hourCycle || t.ext.hc || L.hc
			}
			if (hc === 'h24' && !o.minute && OFFSET_NAMES.has(o.timeZoneName)) {
				throw unsupported('An hour alone at hourCycle h24 with timeZoneName ' + o.timeZoneName)
			}
			if (!L.full && (o.weekday || TEXT_MONTHS.has(o.month) || dateStyle || timeStyle ||
				o.timeZoneName && !OFFSET_NAMES.has(o.timeZoneName))) {
				throw unsupported('This combination of options in ' + loc, 'only numeric dates and times, and offsets; en-US formats every option')
			}
			// The locale ICU resolves: the tag's language and region, and its extensions in use.
			let ext = ''
			if (t.ext.ca && (calendar === undefined || calendar === t.ext.ca)) ext += '-ca-' + t.ext.ca
			if (t.ext.hc && hour12 === undefined && (hourCycle === undefined || hourCycle === t.ext.hc)) ext += '-hc-' + t.ext.hc
			if (t.ext.nu && (numbering === undefined || numbering === t.ext.nu)) ext += '-nu-' + t.ext.nu
			const s = { locale: t.base + (ext ? '-u' + ext : ''), L, z, o, w: widths(o, L, hc, impliedSecond), hc, dateStyle, timeStyle }
			states.set(self, s)
			return self
		}
		function state(self) {
			const s = states.get(self)
			if (!s) throw new TypeError('DateTimeFormat object expected.')
			return s
		}

		// ---- Formatting
		const pad = (n, w) => String(n).padStart(w, '0')
		// en-US names North America's zones only (CLDR's metazones America_Eastern ... Atlantic, and
		// Hawaii's own HST), from 1970 to 9999, the years of ICU's metazones: the metazone, from the
		// zone's abbreviation or its own entry here, and standard or daylight by its offset (BC's
		// permanent daylight time at -7 reads PDT, tzdata's MST). Other zones read GMT+5:30, GMT at 0.
		const META_END = 253402300740 // 9999-12-31 23:59 UTC
		const META_OFFSETS = { E: -5, C: -6, M: -7, P: -8, AK: -9, HA: -10, A: -4 }
		const META_NAMES = { E: 'Eastern', C: 'Central', M: 'Mountain', P: 'Pacific', AK: 'Alaska', HA: 'Hawaii-Aleutian', A: 'Atlantic' }
		// [metazone, since]: before then, the abbreviation's (Inuvik was Pacific until 1979,
		// Adak in Bering's until November 1983).
		const META_OF = { 'America/Edmonton': ['M', -Infinity], 'America/Inuvik': ['M', 294228000],
			'America/Vancouver': ['P', -Infinity], 'America/Winnipeg': ['C', -Infinity],
			'America/Adak': ['HA', 439034400], 'America/Atka': ['HA', 439034400], 'US/Aleutian': ['HA', 439034400] }
		const META_ABBRS = { EST: 'E', EDT: 'E', CST: 'C', CDT: 'C', MST: 'M', MDT: 'M', PST: 'P', PDT: 'P', AKST: 'AK',
			AKDT: 'AK', AST: 'A', ADT: 'A' }
		const NORTH_AMERICA = /^((America|US|Canada)\/|Atlantic\/Bermuda$|Mexico\/(BajaNorte|General)$|(EST|MST|EST5EDT|CST6CDT|MST7MDT|PST8PDT|Navajo|Jamaica)$)/
		// Hawaii's zones: HST at any time, Hawaii-Aleutian Standard Time since its metazone, October 1983
		const HAWAII = new Set(['Pacific/Honolulu', 'US/Hawaii', 'HST', 'Pacific/Johnston'])
		// Zones with those abbreviations in other metazones: Mexico_Pacific, Cuba; Yukon's since
		// November 2020.
		const NOT_META = new Set(['America/Hermosillo', 'America/Mazatlan', 'Mexico/BajaSur', 'America/Havana', 'Cuba'])
		const YUKON = new Set(['America/Dawson', 'America/Whitehorse', 'Canada/Yukon'])
		// {short, long} names (long null: none at t), or null for no North American name.
		function northAmerican(name, at, t) {
			if (HAWAII.has(name)) {
				const long = t >= 436359600 && t < META_END ? 'Hawaii-Aleutian ' + (at.dst ? 'Daylight' : 'Standard') + ' Time' : null
				return { short: at.dst ? 'HDT' : 'HST', long }
			}
			if (t < 0 || t >= META_END || !NORTH_AMERICA.test(name) || NOT_META.has(name)) return null
			if (YUKON.has(name) && t >= 1604214000) return null
			// Chihuahua: Mexico_Pacific until October 2022.
			if (/^America\/(Chihuahua|Ciudad_Juarez)$/.test(name) && at.abbr[0] === 'M' && t < 1667116800) return null
			const own = META_OF[name]
			const meta = own && t >= own[1] ? own[0] : META_ABBRS[at.abbr]
			if (!meta) return null
			const dst = at.off !== META_OFFSETS[meta] * 3600
			return { short: meta + (dst ? 'DT' : 'ST'), long: META_NAMES[meta] + (dst ? ' Daylight Time' : ' Standard Time') }
		}
		// GMT-5, GMT+5:30, GMT-4:56:02; long: GMT-05:00, GMT+05:30; GMT at 0. minus: sv-SE's is U+2212.
		function gmt(off, long, minus) {
			if (off === 0) return 'GMT'
			const a = Math.abs(off), h = Math.floor(a / 3600), m = Math.floor(a / 60) % 60, sec = a % 60
			return 'GMT' + (off < 0 ? minus || '-' : '+') + (long ? pad(h, 2) + ':' + pad(m, 2) : h + (m || sec ? ':' + pad(m, 2) : '')) +
				(sec ? ':' + pad(sec, 2) : '')
		}
		function zoneName(s, at, t, style) {
			if (OFFSET_NAMES.has(style)) return gmt(at.off, style === 'longOffset', s.L.minus)
			const z = s.z.local ? at.named ? s.z.named : null : s.z
			if (z === UTC) return style === 'long' ? 'Coordinated Universal Time' : 'UTC'
			const name = z ? z.name : ''
			const na = northAmerican(name, at, t)
			if (style === 'short') return na ? na.short : gmt(at.off, false)
			if (na && na.long) return na.long
			// British and Irish summer time have names of their own, outside the metazones' years too.
			if ((t < 0 || t >= META_END) && at.off !== 0 && /^(Europe\/(London|Belfast|Jersey|Guernsey|Isle_of_Man|Dublin)|GB|GB-Eire|Eire)$/.test(name)) {
				throw unsupported('A long time zone name for ' + name, 'only North America\'s and UTC')
			}
			// No long name to ICU: outside its metazones' years, Etc/GMT+5, +05:30, a zone the database
			// has not.
			if (t < 0 || t >= META_END || !z || z.fixed !== undefined || /^Etc\//.test(name)) return gmt(at.off, true)
			throw unsupported('A long time zone name for ' + name, 'only North America\'s and UTC')
		}
		function partsOf(s, date) {
			let ms = date === undefined ? Date.now() : Number(date)
			if (!isFinite(ms) || Math.abs(ms) > 8.64e15) throw new RangeError('Provided date is not in valid range.')
			ms = Math.trunc(ms) + 0
			const t = Math.floor(ms / 1000)
			const at = zoneAt(s.z, t, ms)
			const d = civil(ms + at.off * 1000)
			const o = s.o, w = s.w, L = s.L
			const out = []
			const add = (type, value) => out.push({ type, value: String(value) })
			const lit = value => add('literal', value)
			const num = (k, v) => w[k] === '2-digit' ? pad(v, 2) : v

			// The date. The weekday leads one with a month and day ("Thursday, December 3"), follows
			// any other ("December 2026 Thursday").
			const era = d.year > 0 ? d.year : 1 - d.year // ICU writes the year of the era: 1 BC, not 0
			const year = w.year === '2-digit' ? pad(era % 100, 2) : era
			const textMonth = TEXT_MONTHS.has(o.month)
			const monthText = o.month === 'long' ? MONTHS[d.month] : o.month === 'short' ? MONTHS[d.month].slice(0, 3) : MONTHS[d.month][0]
			const weekdayText = o.weekday === 'long' ? WEEKDAYS[d.weekday] : o.weekday === 'short' ? WEEKDAYS[d.weekday].slice(0, 3) : WEEKDAYS[d.weekday][0]
			const hasDate = Boolean(o.year || o.month || o.day)
			const weekdayFirst = !hasDate || o.month && o.day
			if (o.weekday && weekdayFirst) {
				add('weekday', weekdayText)
				if (hasDate) lit(', ')
			}
			let numbers = [], sep = '/' // [type, value] in the locale's order
			if (textMonth) {
				add('month', monthText)
				if (o.day) {
					lit(' ')
					add('day', num('day', d.day))
				}
				if (o.year) {
					lit(o.day ? ', ' : ' ')
					add('year', year)
				}
			} else {
				const fields = { year: ['year', year], month: ['month', num('month', d.month + 1)], day: ['day', num('day', d.day)] }
				let order = 'mdy'
				if (!L.full && o.year && o.month && o.day) {
					order = L.order
					sep = L.sep
				} else if (!L.full && o.month && o.day) {
					order = L.dm[0] === 'd' ? 'dm' : 'md'
					sep = L.dm[1]
				} else if (!L.full && o.year && o.month) {
					order = L.order === 'dmy' ? 'my' : 'ym'
					sep = L.sep
				}
				for (const c of order) {
					const k = { y: 'year', m: 'month', d: 'day' }[c]
					if (o[k]) numbers.push(fields[k])
				}
			}
			numbers.forEach(([type, value], i) => {
				if (i > 0) lit(sep)
				add(type, value)
			})
			if (o.weekday && !weekdayFirst) {
				lit(' ')
				add('weekday', weekdayText)
			}
			const dated = out.length > 0

			// The time
			if (o.hour || o.minute || o.second || o.fractionalSecondDigits) {
				if (dated) {
					// en-US: "December 3, 2026 at 2:05 PM", "12/3/2026, 2:05 PM", "Thursday, 2 PM", but
					// "Thursday 2:05 PM"
					if (!L.full) lit(L.join)
					else if (s.dateStyle) lit(s.dateStyle === 'full' || s.dateStyle === 'long' ? ' at ' : ', ')
					else if (o.month === 'long') lit(' at ')
					else lit(o.weekday && !hasDate && o.hour && o.minute && !o.fractionalSecondDigits && !o.timeZoneName ? ' ' : ', ')
				}
				const h = d.hour
				const twelve = s.hc === 'h12' || s.hc === 'h11'
				if (o.hour) {
					let hv = h
					if (s.hc === 'h12') hv = h % 12 || 12
					else if (s.hc === 'h11') hv = h % 12
					else if (s.hc === 'h24') hv = h || 24
					add('hour', num('hour', hv))
				}
				if (o.minute) {
					if (o.hour) lit(':')
					add('minute', num('minute', d.minute))
				}
				if (o.second) {
					if (o.hour || o.minute) lit(':')
					add('second', num('second', d.second))
				}
				if (o.fractionalSecondDigits) {
					if (o.second) lit(L.decimal || '.')
					add('fractionalSecond', pad(d.ms, 3).slice(0, o.fractionalSecondDigits))
				}
				if (o.hour && twelve) {
					lit(NNBSP)
					add('dayPeriod', L.ampm[h < 12 ? 0 : 1])
				}
			}
			if (o.timeZoneName) {
				lit(o.hour || o.minute || o.second || o.fractionalSecondDigits ? ' ' : !L.full ? L.join : o.month === 'long' ? ' at ' : ', ')
				add('timeZoneName', zoneName(s, at, t, o.timeZoneName))
			}
			return out
		}

		function DateTimeFormat(...args) {
			return create(Object.create(DateTimeFormat.prototype), args[0], args[1], 'any', 'date')
		}
		Object.defineProperty(DateTimeFormat.prototype, 'format', {
			get() {
				const s = state(this)
				return s.bound || (s.bound = date => partsOf(s, date).map(p => p.value).join(''))
			},
			configurable: true,
		})
		DateTimeFormat.prototype.formatToParts = function formatToParts(date) {
			return partsOf(state(this), date)
		}
		DateTimeFormat.prototype.resolvedOptions = function resolvedOptions() {
			const s = state(this)
			const r = { locale: s.locale, calendar: 'gregory', numberingSystem: 'latn', timeZone: s.z.name || 'UTC' }
			if (s.hc) {
				r.hourCycle = s.hc
				r.hour12 = s.hc === 'h12' || s.hc === 'h11'
			}
			if (s.dateStyle || s.timeStyle) {
				if (s.dateStyle) r.dateStyle = s.dateStyle
				if (s.timeStyle) r.timeStyle = s.timeStyle
				return r
			}
			for (const [k] of FIELDS) {
				if (s.o[k] !== undefined) r[k] = /^(hour|minute|second)$/.test(k) ? s.w[k] : s.o[k]
			}
			return r
		}
		Object.defineProperty(DateTimeFormat.prototype, Symbol.toStringTag, { value: 'Intl.DateTimeFormat', configurable: true })
		DateTimeFormat.supportedLocalesOf = function supportedLocalesOf(locales) {
			const list = locales === undefined ? [] : typeof locales === 'string' ? [locales] : Array.from(Object(locales))
			return [...new Set(list.map(parseTag).filter(t => RESOLVES[t.base] && !t.script).map(t => t.tag))]
		}

		// Date's locale methods, on the same formatter.
		const toLocale = (name, required, defaults) => Object.defineProperty(Date.prototype, name, {
			value: { [name](...args) {
				const t = Date.prototype.getTime.call(this) // a TypeError on anything but a Date
				if (isNaN(t)) return 'Invalid Date'
				return partsOf(state(create({}, args[0], args[1], required, defaults)), t).map(p => p.value).join('')
			} }[name],
			writable: true,
			configurable: true,
		})
		toLocale('toLocaleString', 'any', 'all')
		toLocale('toLocaleDateString', 'date', 'date')
		toLocale('toLocaleTimeString', 'time', 'time')

		const Intl = { DateTimeFormat }
		Object.defineProperty(Intl, Symbol.toStringTag, { value: 'Intl', configurable: true })
		return Intl
	})()
	Object.defineProperty(g, 'Intl', { value: intl, writable: true, configurable: true })

	const baseline = new Set(Object.getOwnPropertyNames(g))
	// A function of the global scope only: the script sees none of this file's names.
	const evaluate = new Function('__speedrun_script', '"use strict"; return eval(__speedrun_script)')
	let env = {}

	return {
		setEnv(text) {
			env = JSON.parse(text)
		},
		setCopiedText(text) {
			maestro.copiedText = text
		},
		setFakerData(text) {
			fakerText = text
		},
		random,
		run(script) {
			for (const k of Object.getOwnPropertyNames(g)) {
				if (!baseline.has(k)) {
					try {
						delete g[k]
					} catch (e) {}
				}
			}
			for (const k of Object.keys(env)) if (!PERMANENT.has(k)) g[k] = env[k]
			return show(evaluate(script), 0)
		},
	}
})
