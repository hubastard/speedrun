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
	// error. Formats as GraalJS does with ICU 76, from ICU's own data (natives.intlData: js/intl/data.json,
	// written by dev/intl/IntlData.java): ICU's pattern generator picks the pattern for the options,
	// ported below, and the pattern is formatted with the locale's names. The locales of 36
	// languages (those whose dates use Latin digits and the Gregorian calendar). Time zones are
	// ICU's, their rules from the system's tz database (natives.zone: TZif files, read with their
	// POSIX rule for the years after their last transition); this machine's zone is the C
	// library's, as Date's local time is. What it cannot format as ICU would (another locale,
	// calendar or numbering system, generic time zone names, long ones but in English and UTC's)
	// is a RangeError that says so, never a wrong date.
	let intlData = null
	const icu = () => intlData || (intlData = JSON.parse(natives.intlData()))
	const intl = (function () {
		const DAY = 86400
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

		// ---- Time zones: name -> {name (ICU's canonical name), id (the zone of its names), fixed
		// (seconds east of UTC)} or that with a parsed TZif file
		const UTC = { name: 'UTC', id: 'Etc/UTC', fixed: 0 }
		const zones = new Map(), byName = new Map() // by the name given, by the database's
		let icuZones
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
			for (let i = 0; i < h.type; i++, p += 6) types.push({ off: v.getInt32(p), dst: v.getUint8(p + 4) !== 0 })
			p += h.char + h.leap * (size + 4) + h.isstd + h.isut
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
			if (!r.dst) return { off: r.stdOff, dst: false }
			const y = civil((t + r.stdOff) * 1000).year
			const start = ruleDay(r.start, y) * DAY + r.start.at - r.stdOff // given in standard time
			const end = ruleDay(r.end, y) * DAY + r.end.at - r.dstOff // given in daylight time
			const dst = start < end ? t >= start && t < end : !(t >= end && t < start)
			return { off: dst ? r.dstOff : r.stdOff, dst }
		}
		// {off, dst} at t (seconds since the epoch, UTC; ms: the same in milliseconds). This
		// machine's zone has the C library's offset, as Date's local time has it, and is the
		// database's zone it names when their offsets agree (named: its names apply).
		function zoneAt(z, t, ms) {
			if (z.local) {
				const off = -new Date(ms).getTimezoneOffset() * 60
				const at = z.named && zoneAt(z.named, t, ms)
				return at && Math.trunc(at.off / 60) * 60 === off ? { off, dst: at.dst, named: true } : { off, dst: false, named: false }
			}
			if (z.fixed !== undefined) return { off: z.fixed, dst: false }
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
		// A zone by its name, in any case ("america/new_york"), as ICU has it: ICU's canonical name
		// ("Asia/Calcutta" for "Asia/Kolkata"), the rules the system's database has for it; offsets
		// ("+05:30", "-0800", "+05"). null for a zone ICU has not; a RangeError for one the database
		// has not, or when there is no database to look in.
		function zone(name) {
			const key = String(name)
			if (zones.has(key)) return zones.get(key)
			let z = null
			const m = /^([+-])(\d{2})(?::?(\d{2}))?$/.exec(key)
			if (m && Number(m[2]) <= 23 && Number(m[3] || 0) <= 59) {
				z = { name: m[1] + m[2] + ':' + (m[3] || '00'), fixed: (m[1] === '-' ? -1 : 1) * (Number(m[2]) * 3600 + Number(m[3] || 0) * 60) }
			} else {
				if (!icuZones) {
					icuZones = new Map()
					const all = icu().zones
					for (const id of Object.keys(all)) icuZones.set(id.toUpperCase(), [id, all[id] === 1 ? id : all[id]])
				}
				const known = icuZones.get(key.toUpperCase())
				if (known && known[1] === 'UTC') {
					z = UTC
				} else if (known) {
					// The database may have the zone under another of its names only: ICU's canonical
					// names are often the old ones (Asia/Calcutta), which Debian's tzdata leaves to
					// tzdata-legacy.
					let rules = systemZone(known[1]) || systemZone(known[0])
					for (const [id, canonical] of icuZones.values()) {
						if (rules) break
						if (canonical === known[1] && id !== known[0] && id !== known[1]) rules = systemZone(id)
					}
					if (!rules) throw new RangeError('The time zone ' + known[0] + ' is not in this computer\'s time zone database')
					z = Object.assign({ name: known[1], id: known[1] }, rules)
				}
			}
			zones.set(key, z)
			return z
		}
		// A zone's rules in the system's database: its TZif file, parsed; null when it has none.
		function systemZone(name) {
			const found = natives.zone(name)
			if (found && found.missing) {
				throw new RangeError('No time zone database in ' + found.missing + ' (for ' + name + '): install the tzdata ' +
					'package, or set TZDIR to a zoneinfo directory')
			}
			if (!found) return null
			if (!byName.has(found.name)) {
				let rules = null
				try {
					rules = tzif(found.data)
				} catch (e) {} // a damaged file: no zone
				byName.set(found.name, rules)
			}
			return byName.get(found.name)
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

		// ---- Locales: ICU's (intlData, js/intl/data.json). A locale's data is stored as its
		// differences from a base locale's: {key: value}, {key: {diff: {k: v or null}}} for a table,
		// null for a key it has not.
		const localeCache = new Map()
		function localeData(tag) {
			let d = localeCache.get(tag)
			if (d) return d
			d = JSON.parse(icu().locales[tag])
			if (d.base) {
				const own = d
				d = Object.assign({}, localeData(own.base))
				for (const k of Object.keys(own)) {
					const v = own[k]
					if (k === 'base') continue
					if (v === null) delete d[k]
					else if (typeof v === 'object' && !Array.isArray(v) && v.diff) {
						const table = Object.assign({}, d[k])
						for (const x of Object.keys(v.diff)) {
							if (v.diff[x] === null) delete table[x]
							else table[x] = v.diff[x]
						}
						d[k] = table
					} else d[k] = v
				}
			}
			d.gens = {}
			localeCache.set(tag, d)
			return d
		}
		let availableTags
		const available = () => availableTags || (availableTags = new Set(icu().available))
		// GraalJS's locale aliases.
		const LANGUAGE_ALIASES = { iw: 'he', in: 'id', ji: 'yi', tl: 'fil' }
		// "en-us-u-hc-h23" -> {tag: "en-US-u-hc-h23", base: "en-US", ext: {hc: "h23"}} (base: the tag
		// without its extensions); a RangeError for what is no language tag, as ICU's.
		function parseTag(tag) {
			if (typeof tag !== 'string' && (typeof tag !== 'object' || tag === null)) {
				throw new TypeError('String or Object expected in locales list, got ' + (tag === null ? 'null' : typeof tag))
			}
			const s = String(tag)
			if (!/^[a-z]{2,3}(-[a-z]{4})?(-([a-z]{2}|\d{3}))?(-([a-z\d]{5,8}|\d[a-z\d]{3}))*(-[a-wyz\d](-[a-z\d]{2,8})+)*(-x(-[a-z\d]{1,8})+)?$/i.test(s)) {
				throw new RangeError('Language tag is not well-formed: ' + s)
			}
			const parts = s.toLowerCase().split('-')
			parts[0] = LANGUAGE_ALIASES[parts[0]] || parts[0]
			const r = { ext: {} }
			let i = 1
			if (parts[i] && /^[a-z]{4}$/.test(parts[i])) parts[i] = parts[i][0].toUpperCase() + parts[i++].slice(1)
			if (parts[i] && /^([a-z]{2}|\d{3})$/.test(parts[i])) parts[i] = parts[i++].toUpperCase()
			while (parts[i] && parts[i].length > 1) i++ // variants
			r.base = parts.slice(0, i).join('-')
			for (let u = parts.indexOf('u'); u > 0 && u + 2 < parts.length && parts[u + 1].length === 2; u += 2) {
				if (/^(ca|hc|nu)$/.test(parts[u + 1]) && !(parts[u + 1] in r.ext)) r.ext[parts[u + 1]] = parts[u + 2]
			}
			r.tag = parts.join('-')
			return r
		}
		// The locale ICU has for a tag, as GraalJS looks it up: the tag, then less of it, as long as
		// ICU has none; null when it has none.
		function availableLocale(base) {
			for (let c = base; ;) {
				if (available().has(c)) return c
				let pos = c.lastIndexOf('-')
				if (pos < 0) return null
				if (pos >= 2 && c[pos - 2] === '-') pos -= 2
				c = c.slice(0, pos)
			}
		}
		// The locale ICU would pick from a list: the first it has, else the default, en-US. A
		// RangeError for one ICU has and this has not.
		function pickLocale(locales) {
			const list = (locales === undefined ? [] : typeof locales === 'string' ? [locales] : Array.from(Object(locales))).map(parseTag)
			for (const t of list) {
				const found = availableLocale(t.base)
				if (!found) continue
				if (!icu().locales[found]) {
					throw unsupported('The locale ' + found, 'it formats the locales of ' + LANGUAGES)
				}
				return { locale: found, ext: t.ext }
			}
			return { locale: 'en-US', ext: {} }
		}
		const LANGUAGES = 'English, French, German, Spanish, Italian, Portuguese, Dutch, Swedish, Danish, Norwegian, Finnish, ' +
			'Polish, Czech, Slovak, Hungarian, Romanian, Greek, Turkish, Russian, Ukrainian, Bulgarian, Croatian, Serbian, ' +
			'Slovenian, Estonian, Latvian, Lithuanian, Catalan, Japanese, Chinese, Korean, Vietnamese, Indonesian, Malay, ' +
			'Hindi and Hebrew'

		// ---- ICU's DateTimePatternGenerator (ICU4J 76's, ported): the best pattern for a skeleton
		// ("yMMMd" -> "MMM d, y"), from a locale's patterns.
		const ERA = 0, YEAR = 1, MONTH = 3, WEEKDAY = 6, DAYPERIOD = 10, HOUR = 11, MINUTE = 12, SECOND = 13,
			FRACTIONAL_SECOND = 14, TYPE_LIMIT = 16
		const DATE_MASK = (1 << DAYPERIOD) - 1, TIME_MASK = (1 << TYPE_LIMIT) - 1 - DATE_MASK
		const FRACTIONAL_MASK = 1 << FRACTIONAL_SECOND, SECOND_AND_FRACTIONAL_MASK = (1 << SECOND) | FRACTIONAL_MASK
		const DELTA = 0x10, NUMERIC = 0x100, NARROW = -0x101, SHORTER = -0x102, SHORT = -0x103, LONG = -0x104,
			EXTRA_FIELD = 0x10000, MISSING_FIELD = 0x1000
		const MATCH_NO_OPTIONS = 0, MATCH_HOUR_FIELD_LENGTH = 1 << HOUR
		// [pattern character, field, weight, minimum length, maximum length]
		const TYPES = [
			['G', ERA, SHORT, 1, 3], ['G', ERA, LONG, 4], ['G', ERA, NARROW, 5],
			['y', YEAR, NUMERIC, 1, 20], ['Y', YEAR, NUMERIC + DELTA, 1, 20], ['u', YEAR, NUMERIC + 2 * DELTA, 1, 20],
			['r', YEAR, NUMERIC + 3 * DELTA, 1, 20], ['U', YEAR, SHORT, 1, 3], ['U', YEAR, LONG, 4], ['U', YEAR, NARROW, 5],
			['Q', 2, NUMERIC, 1, 2], ['Q', 2, SHORT, 3], ['Q', 2, LONG, 4], ['Q', 2, NARROW, 5],
			['q', 2, NUMERIC + DELTA, 1, 2], ['q', 2, SHORT - DELTA, 3], ['q', 2, LONG - DELTA, 4], ['q', 2, NARROW - DELTA, 5],
			['M', MONTH, NUMERIC, 1, 2], ['M', MONTH, SHORT, 3], ['M', MONTH, LONG, 4], ['M', MONTH, NARROW, 5],
			['L', MONTH, NUMERIC + DELTA, 1, 2], ['L', MONTH, SHORT - DELTA, 3], ['L', MONTH, LONG - DELTA, 4],
			['L', MONTH, NARROW - DELTA, 5], ['l', MONTH, NUMERIC + DELTA, 1, 1],
			['w', 4, NUMERIC, 1, 2], ['W', 5, NUMERIC, 1],
			['E', WEEKDAY, SHORT, 1, 3], ['E', WEEKDAY, LONG, 4], ['E', WEEKDAY, NARROW, 5], ['E', WEEKDAY, SHORTER, 6],
			['c', WEEKDAY, NUMERIC + 2 * DELTA, 1, 2], ['c', WEEKDAY, SHORT - 2 * DELTA, 3], ['c', WEEKDAY, LONG - 2 * DELTA, 4],
			['c', WEEKDAY, NARROW - 2 * DELTA, 5], ['c', WEEKDAY, SHORTER - 2 * DELTA, 6],
			['e', WEEKDAY, NUMERIC + DELTA, 1, 2], ['e', WEEKDAY, SHORT - DELTA, 3], ['e', WEEKDAY, LONG - DELTA, 4],
			['e', WEEKDAY, NARROW - DELTA, 5], ['e', WEEKDAY, SHORTER - DELTA, 6],
			['d', 7, NUMERIC, 1, 2], ['g', 7, NUMERIC + DELTA, 1, 20], ['D', 8, NUMERIC, 1, 3], ['F', 9, NUMERIC, 1],
			['a', DAYPERIOD, SHORT, 1, 3], ['a', DAYPERIOD, LONG, 4], ['a', DAYPERIOD, NARROW, 5],
			['b', DAYPERIOD, SHORT - DELTA, 1, 3], ['b', DAYPERIOD, LONG - DELTA, 4], ['b', DAYPERIOD, NARROW - DELTA, 5],
			['B', DAYPERIOD, SHORT - 3 * DELTA, 1, 3], ['B', DAYPERIOD, LONG - 3 * DELTA, 4], ['B', DAYPERIOD, NARROW - 3 * DELTA, 5],
			['H', HOUR, NUMERIC + 10 * DELTA, 1, 2], ['k', HOUR, NUMERIC + 11 * DELTA, 1, 2], ['h', HOUR, NUMERIC, 1, 2],
			['K', HOUR, NUMERIC + DELTA, 1, 2],
			['m', MINUTE, NUMERIC, 1, 2], ['s', SECOND, NUMERIC, 1, 2], ['A', SECOND, NUMERIC + DELTA, 1, 1000],
			['S', FRACTIONAL_SECOND, NUMERIC, 1, 1000],
			['v', 15, SHORT - 2 * DELTA, 1], ['v', 15, LONG - 2 * DELTA, 4], ['z', 15, SHORT, 1, 3], ['z', 15, LONG, 4],
			['Z', 15, NARROW - DELTA, 1, 3], ['Z', 15, LONG - DELTA, 4], ['Z', 15, SHORT - DELTA, 5], ['O', 15, SHORT - DELTA, 1],
			['O', 15, LONG - DELTA, 4], ['V', 15, SHORT - DELTA, 1], ['V', 15, LONG - DELTA, 2], ['V', 15, LONG - 1 - DELTA, 3],
			['V', 15, LONG - 2 - DELTA, 4], ['X', 15, NARROW - DELTA, 1], ['X', 15, SHORT - DELTA, 2], ['X', 15, LONG - DELTA, 4],
			['x', 15, NARROW - DELTA, 1], ['x', 15, SHORT - DELTA, 2], ['x', 15, LONG - DELTA, 4],
		]
		const CANONICAL_ITEMS = new Set(['G', 'y', 'Q', 'M', 'w', 'W', 'E', 'd', 'D', 'F', 'a', 'H', 'm', 's', 'S', 'v'])
		function canonicalIndex(s) {
			let best = -1
			for (let i = 0; i < TYPES.length; i++) {
				const row = TYPES[i]
				if (row[0] !== s[0]) continue
				best = i
				if (row[3] > s.length || row[row.length - 1] < s.length) continue
				return i
			}
			return best
		}
		// A pattern's literals and fields: ["literal", {s: "MMM", index (in TYPES)}, ...].
		function parsePattern(p) {
			const items = []
			let lit = ''
			for (let i = 0; i < p.length;) {
				const c = p[i]
				if (c === '\'') {
					if (p[i + 1] === '\'') {
						lit += '\''
						i += 2
						continue
					}
					let j = i + 1
					for (; j < p.length; j++) {
						if (p[j] !== '\'') lit += p[j]
						else if (p[j + 1] === '\'') lit += p[j++]
						else break
					}
					i = j + 1
				} else if (/[A-Za-z]/.test(c)) {
					if (lit) items.push(lit)
					lit = ''
					let j = i
					while (p[j] === c) j++
					const s = p.slice(i, j), index = canonicalIndex(s)
					if (index < 0) throw new RangeError('Illegal pattern character "' + c + '" in "' + p + '"')
					items.push({ s, index })
					i = j
				} else {
					lit += c
					i++
				}
			}
			if (lit) items.push(lit)
			return items
		}
		const quote = s => /[A-Za-z']/.test(s) ? '\'' + s.replace(/'/g, '\'\'') + '\'' : s
		// DateTimeMatcher: a skeleton's fields (characters and lengths) and their weights.
		function matcher(pattern) {
			const type = new Array(TYPE_LIMIT).fill(0), chars = new Array(TYPE_LIMIT).fill(''), lens = new Array(TYPE_LIMIT).fill(0)
			for (const item of parsePattern(pattern)) {
				if (typeof item === 'string') continue
				const row = TYPES[item.index], field = row[1]
				if (lens[field]) {
					const c1 = chars[field], c2 = item.s[0]
					if ((c1 === 'r' && (c2 === 'U' || c2 === 'y')) || ((c1 === 'U' || c1 === 'y') && c2 === 'r')) continue
					throw new RangeError('Conflicting fields ' + c1 + ', ' + item.s + ' in ' + pattern)
				}
				chars[field] = item.s[0]
				lens[field] = item.s.length
				type[field] = row[2] > 0 ? row[2] + item.s.length : row[2]
			}
			// A minute and fractional seconds: seconds too.
			if (lens[MINUTE] && lens[FRACTIONAL_SECOND] && !lens[SECOND]) {
				chars[SECOND] = 's'
				lens[SECOND] = 1
				type[SECOND] = NUMERIC + 1
			}
			// A 12-hour hour has a day period (a, added: left out of the skeleton), a 24-hour one none.
			let added = false
			if (lens[HOUR]) {
				if (chars[HOUR] === 'h' || chars[HOUR] === 'K') {
					if (!lens[DAYPERIOD]) {
						chars[DAYPERIOD] = 'a'
						lens[DAYPERIOD] = 1
						type[DAYPERIOD] = SHORT
						added = true
					}
				} else if (lens[DAYPERIOD]) {
					chars[DAYPERIOD] = ''
					lens[DAYPERIOD] = type[DAYPERIOD] = 0
				}
			}
			return { type, chars, lens, added }
		}
		function canonicalChar(field, c) {
			if (c === 'h' || c === 'K') return 'h'
			return TYPES.find(row => row[1] === field)[0]
		}
		// The skeleton ("yMMMd"); canonical: M for L, E for c, h for K, H for k...
		function skeletonOf(m, canonical) {
			let s = ''
			for (let i = 0; i < TYPE_LIMIT; i++) {
				if (m.added && i === DAYPERIOD) continue
				if (m.lens[i]) s += (canonical ? canonicalChar(i, m.chars[i]) : m.chars[i]).repeat(m.lens[i])
			}
			return s
		}
		const fieldMask = m => m.type.reduce((mask, t, i) => t ? mask | (1 << i) : mask, 0)
		function distance(source, trial, includeMask, info) {
			let d = 0
			info.missing = info.extra = 0
			for (let i = 0; i < TYPE_LIMIT; i++) {
				const mine = includeMask & (1 << i) ? source.type[i] : 0, other = trial.type[i]
				if (mine === other) continue
				if (mine === 0) {
					d += EXTRA_FIELD
					info.extra |= 1 << i
				} else if (other === 0) {
					d += MISSING_FIELD
					info.missing |= 1 << i
				} else d += Math.abs(mine - other)
			}
			return d
		}
		// The generator's order: its skeletons' fields, descending.
		function compareSkeletons(a, b) {
			for (let i = 0; i < TYPE_LIMIT; i++) {
				const c = (a.chars[i] ? a.chars[i].charCodeAt(0) : 0) - (b.chars[i] ? b.chars[i].charCodeAt(0) : 0)
				if (c) return c
				if (a.lens[i] !== b.lens[i]) return a.lens[i] - b.lens[i]
			}
			return 0
		}
		// A locale's generator; with an hour cycle from its tag (-u-hc-, hours: its default hour
		// character); noStd: without the date and time styles' patterns (as Calendar's).
		const HOUR_CHARS = { h11: 'K', h12: 'h', h23: 'H', h24: 'k' }
		const HOUR_CYCLES = { K: 'h11', h: 'h12', H: 'h23', k: 'h24' }
		function generator(L, hours, noStd) {
			const key = (noStd ? 'n' : 'g') + (hours || '')
			if (L.gens[key]) return L.gens[key]
			const entries = []
			for (const skeleton of Object.keys(L.dtpg)) {
				const v = L.dtpg[skeleton], specified = !Array.isArray(v)
				if (noStd && !specified && !CANONICAL_ITEMS.has(skeleton)) continue
				entries.push({ m: matcher(skeleton), pattern: specified ? v : v[0], specified })
			}
			entries.sort((a, b) => compareSkeletons(b.m, a.m))
			const dt = noStd ? ['{1} {0}', '{1} {0}', '{1} {0}', '{1} {0}'] : L.dt
			return (L.gens[key] = { entries, dt, append: L.append, names: L.names, decimal: L.decimal, hc: hours ? HOUR_CHARS[hours] : L.hc })
		}
		function bestRaw(g, source, includeMask, info) {
			let bestDistance = Infinity, bestMissing = -Infinity
			const best = { pattern: '', skeleton: null }, temp = {}
			for (const e of g.entries) {
				const d = distance(source, e.m, includeMask, temp)
				if (d < bestDistance || (d === bestDistance && bestMissing < temp.missing)) {
					bestDistance = d
					bestMissing = temp.missing
					best.pattern = e.pattern
					best.skeleton = e.specified ? e.m : null
					info.missing = temp.missing
					info.extra = temp.extra
					if (d === 0) break
				}
			}
			return best
		}
		// The found pattern with the requested fields' characters and lengths.
		function adjustFields(g, found, request, fixFractional, options) {
			let out = ''
			for (const item of parsePattern(found.pattern)) {
				if (typeof item === 'string') {
					out += quote(item)
					continue
				}
				let field = item.s
				const type = TYPES[item.index][1]
				if (fixFractional && type === SECOND) {
					field += g.decimal + request.chars[FRACTIONAL_SECOND].repeat(request.lens[FRACTIONAL_SECOND])
				} else if (request.type[type] !== 0) {
					const reqChar = request.chars[type]
					let reqLen = request.lens[type]
					if (reqChar === 'E' && reqLen < 3) reqLen = 3
					let len = reqLen
					const skeleton = found.skeleton
					if ((type === HOUR && !(options & MATCH_HOUR_FIELD_LENGTH)) || type === MINUTE || type === SECOND) {
						len = field.length
					} else if (skeleton && reqChar !== 'c' && reqChar !== 'e') {
						const numeric = TYPES[item.index][2] > 0, skeletonNumeric = skeleton.type[type] > 0
						if (skeleton.lens[type] === reqLen || numeric !== skeletonNumeric) len = field.length
					}
					let c = type !== HOUR && type !== MONTH && type !== WEEKDAY && (type !== YEAR || reqChar === 'Y') ? reqChar : field[0]
					if (c === 'E' && len < 3) c = 'e'
					if (type === HOUR) {
						const def = g.hc
						if (reqChar === def) c = def
						else if (reqChar === 'h' && def === 'K') c = 'K'
						else if (reqChar === 'H' && def === 'k') c = 'k'
						else if (reqChar === 'k' && def === 'H') c = 'H'
						else if (reqChar === 'K' && def === 'h') c = 'h'
					}
					field = c.repeat(len)
				}
				out += field
			}
			return out
		}
		// ICU's SimpleFormatter: {0}, {1}... replaced; '' is ', and '{' quotes.
		function formatRaw(p, values) {
			let out = '', quoted = false
			for (let i = 0; i < p.length; i++) {
				const c = p[i]
				if (c === '\'') {
					if (p[i + 1] === '\'') {
						out += '\''
						i++
					} else if (quoted) {
						quoted = false
					} else if (p[i + 1] === '{' || p[i + 1] === '}') {
						quoted = true
					} else out += c
				} else if (!quoted && c === '{') {
					const m = /^\{(\d+)\}/.exec(p.slice(i))
					out += values[Number(m[1])]
					i += m[0].length - 1
				} else out += c
			}
			return out
		}
		// The fields a pattern lacks, each appended in the locale's way ("2026 (day: 4)").
		function bestAppending(g, source, missingFields, options) {
			if (!missingFields) return null
			const info = {}
			const found = bestRaw(g, source, missingFields, info)
			let result = adjustFields(g, found, source, false, options), fix = false
			while (info.missing) {
				if ((info.missing & SECOND_AND_FRACTIONAL_MASK) === FRACTIONAL_MASK &&
					(missingFields & SECOND_AND_FRACTIONAL_MASK) === SECOND_AND_FRACTIONAL_MASK) {
					found.pattern = result
					fix = true
					result = adjustFields(g, found, source, true, options)
					info.missing &= ~FRACTIONAL_MASK
					continue
				}
				const starting = info.missing
				const temp = adjustFields(g, bestRaw(g, source, info.missing, info), source, fix, options)
				const top = 31 - Math.clz32(starting & ~info.missing)
				result = formatRaw(g.append[top], [result, temp, '\'' + g.names[top] + '\''])
			}
			return result
		}
		// 'j' and 'J' as the locale's hour (with a day period for a 12-hour one).
		function mapHours(g, skeleton) {
			return skeleton.replace(/j+|J/g, s => {
				if (s === 'J') return 'H'
				const extra = s.length - 1, hour = g.hc
				const period = hour === 'H' || hour === 'k' ? 0 : extra < 2 ? 1 : 3 + (extra >> 1)
				return 'a'.repeat(period) + hour.repeat(1 + (extra & 1))
			})
		}
		function bestPattern(g, skeleton, options) {
			const current = matcher(mapHours(g, skeleton))
			const info = {}
			const best = bestRaw(g, current, -1, info)
			if (!info.missing && !info.extra) return adjustFields(g, best, current, false, options)
			const needed = fieldMask(current)
			const date = bestAppending(g, current, needed & DATE_MASK, options)
			const time = bestAppending(g, current, needed & TIME_MASK, options)
			if (date === null) return time === null ? '' : time
			if (time === null) return date
			// The date and time joined as the month's width says: full, long, medium, short.
			const canonical = skeletonOf(current, true), first = canonical.indexOf('M')
			const monthLength = first < 0 ? 0 : canonical.lastIndexOf('M') - first + 1
			const style = monthLength === 4 ? canonical.includes('E') ? 0 : 1 : monthLength === 3 ? 2 : 3
			return formatRaw(g.dt[style], [time, date])
		}
		// A pattern's hour cycle (its first hour field's), and the pattern with another.
		function cycleOf(p) {
			let quoted = false
			for (const c of p) {
				if (c === '\'') quoted = !quoted
				else if (!quoted && HOUR_CYCLES[c]) return HOUR_CYCLES[c]
			}
			return null
		}
		function withCycle(p, hc) {
			let quoted = false, out = ''
			for (const c of p) {
				if (c === '\'') quoted = !quoted
				out += !quoted && HOUR_CYCLES[c] ? HOUR_CHARS[hc] : c
			}
			return out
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
		// GraalJS's skeleton for the options.
		const SKELETON = {
			weekday: { narrow: 'eeeee', short: 'eee', long: 'eeee' }, era: { narrow: 'GGGGG', short: 'GGG', long: 'GGGG' },
			year: { '2-digit': 'yy', numeric: 'y' }, month: { '2-digit': 'MM', numeric: 'M', narrow: 'MMMMM', short: 'MMM', long: 'MMMM' },
			day: { '2-digit': 'dd', numeric: 'd' }, dayPeriod: { narrow: 'BBBBB', short: 'B', long: 'BBBB' },
			minute: { '2-digit': 'mm', numeric: 'm' }, second: { '2-digit': 'ss', numeric: 's' },
			timeZoneName: { short: 'z', long: 'zzzz', shortOffset: 'O', longOffset: 'OOOO', shortGeneric: 'v', longGeneric: 'vvvv' },
		}
		function skeletonFor(o, hc) {
			let s = ''
			for (const k of ['weekday', 'era', 'year', 'month', 'day', 'dayPeriod']) if (o[k]) s += SKELETON[k][o[k]]
			if (o.hour) s += HOUR_CHARS[hc].repeat(o.hour === '2-digit' ? 2 : 1)
			if (o.minute) s += SKELETON.minute[o.minute]
			if (o.second) s += SKELETON.second[o.second]
			if (o.fractionalSecondDigits) s += 'S'.repeat(o.fractionalSecondDigits)
			if (o.timeZoneName) s += SKELETON.timeZoneName[o.timeZoneName]
			return s
		}
		const states = new WeakMap()
		// required: 'any', 'date' or 'time'; defaults: 'date', 'time' or 'all' (ECMA-402's
		// ToDateTimeOptions, as toLocaleString, toLocaleDateString and toLocaleTimeString use it).
		// The pattern as GraalJS gets it from ICU.
		function create(self, locales, options, required, defaults) {
			const t = pickLocale(locales)
			const L = localeData(t.locale)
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
			if (ca !== undefined && ca !== 'gregory' && ca !== 'gregorian') throw unsupported('The calendar ' + ca)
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
			} else {
				const has = keys => keys.some(k => o[k] !== undefined)
				let needDefaults = true
				if ((required === 'date' || required === 'any') && has(['weekday', 'year', 'month', 'day'])) needDefaults = false
				if ((required === 'time' || required === 'any') &&
					has(['dayPeriod', 'hour', 'minute', 'second', 'fractionalSecondDigits'])) needDefaults = false
				if (needDefaults && (defaults === 'date' || defaults === 'all')) o.year = o.month = o.day = 'numeric'
				if (needDefaults && (defaults === 'time' || defaults === 'all')) o.hour = o.minute = o.second = 'numeric'
			}
			if (o.timeZoneName && /Generic$/.test(o.timeZoneName)) throw unsupported('timeZoneName ' + o.timeZoneName)

			// The hour cycle: the tag's (-u-hc-, which the generator then has as its default), the
			// option's, the locale's; hour12 picks the locale's 12- or 24-hour one.
			let hc, hours
			if (hour12 === undefined) {
				if (HOUR_CHARS[t.ext.hc] && (hourCycle === undefined || hourCycle === t.ext.hc)) hc = hours = t.ext.hc
				else hc = hourCycle
			}
			const g = generator(L, hours)
			const hcDefault = HOUR_CYCLES[g.hc]
			if (!hc) hc = hcDefault
			if (hour12 !== undefined) {
				hc = hour12 ? hcDefault === 'h11' || hcDefault === 'h23' ? 'h11' : 'h12' : t.ext.hc === 'h24' ? 'h24' : 'h23'
			}

			const r = {} // resolvedOptions' fields, as the pattern has them
			let pattern, cycle = null
			if (!dateStyle && !timeStyle) {
				pattern = bestPattern(g, skeletonFor(o, hc), MATCH_HOUR_FIELD_LENGTH)
				const has = chars => [...chars].some(c => pattern.includes(c))
				if (has('eEc')) r.weekday = o.weekday
				if (has('G')) r.era = o.era
				if (has('YyUu')) r.year = o.year
				if (has('ML')) r.month = o.month
				if (has('dDFg')) r.day = o.day
				if (has('Bb')) r.dayPeriod = o.dayPeriod
				if (has('hHKk')) {
					r.hour = /hh|HH|KK|kk/.test(pattern) ? '2-digit' : 'numeric'
					cycle = hc
				}
				if (pattern.includes('m')) r.minute = pattern.includes('mm') ? '2-digit' : 'numeric'
				if (pattern.includes('s')) r.second = pattern.includes('ss') ? '2-digit' : 'numeric'
				if (has('SA')) r.fractionalSecondDigits = o.fractionalSecondDigits
			} else {
				// With an hour cycle in the tag, ICU's time styles come from the generator.
				const times = hours ? ['jmmsszzzz', 'jmmssz', 'jmmss', 'jmm'].map(s => bestPattern(generator(L, hours, true), s, MATCH_NO_OPTIONS))
					: L.timeStyles
				const d = STYLES.indexOf(dateStyle), tm = STYLES.indexOf(timeStyle)
				pattern = !timeStyle ? L.dateStyles[d] : !dateStyle ? times[tm] : formatRaw(L.dt[d], [times[tm], L.dateStyles[d]])
				if (timeStyle) cycle = hc
			}
			// A pattern with another hour cycle than the one asked for: the generator's for the
			// same fields, with that one.
			if (cycle !== cycleOf(pattern)) pattern = withCycle(bestPattern(g, withCycle(skeletonOf(matcher(pattern)), hc), MATCH_HOUR_FIELD_LENGTH), hc)

			// The locale ICU resolves: the tag's, and its extensions in use.
			let ext = ''
			if (t.ext.ca && (calendar === undefined || calendar === t.ext.ca)) ext += '-ca-' + t.ext.ca
			if (hours) ext += '-hc-' + hours
			if (t.ext.nu && (numbering === undefined || numbering === t.ext.nu)) ext += '-nu-' + t.ext.nu
			const items = parsePattern(pattern)
			const s = { locale: t.locale + (ext ? '-u' + ext : ''), L, z, items, r, hc: cycle, timeZoneName: o.timeZoneName, dateStyle, timeStyle,
				hasMinute: items.some(f => f.s && f.s[0] === 'm'), hasSecond: items.some(f => f.s && f.s[0] === 's') }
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
		// Metazones: ICU's, from 1970 to 9999 (in milliseconds since the epoch).
		const META_FROM = 0, META_TO = 253402300740000
		function metazone(id, ms) {
			for (const m of icu().meta[id] || []) {
				if (ms >= (m.length > 1 ? m[1] * 1000 : META_FROM) && ms < (m.length > 1 ? m[2] * 1000 : META_TO)) return m[0]
			}
			return null
		}
		// The localized GMT format: GMT, GMT+1, GMT+05:30 (long: GMT+01:00), GMT-4:56:02.
		function localizedGMT(L, off, short) {
			if (off === 0) return L.gmtZero
			const a = Math.abs(off), h = Math.floor(a / 3600), m = Math.floor(a / 60) % 60, sec = a % 60
			const kind = (off < 0 ? 'NEGATIVE_' : 'POSITIVE_') + (sec ? 'HMS' : m || !short ? 'HM' : 'H')
			const offset = L.gmtOffsets.find(p => p.startsWith(kind + '=')).slice(kind.length + 1)
			let text = ''
			for (const item of parsePattern(offset)) {
				if (typeof item === 'string') text += item
				else text += item.s[0] === 'H' ? pad(h, short ? 1 : 2) : pad(item.s[0] === 'm' ? m : sec, 2)
			}
			return formatRaw(L.gmt, [text])
		}
		// z (short: zzzz long): the zone's name, else its metazone's, at that time, standard or
		// daylight; the localized GMT format when ICU has neither. Long names in English only (and
		// UTC's): a RangeError for one ICU would have in another language.
		let englishLong
		function specificName(s, at, ms, long) {
			const id = s.z.local ? at.named ? s.z.named.id : null : s.z.id
			if (!id) return null
			const names = s.L[long ? 'longZones' : 'shortZones'] || {}, kind = at.dst ? 1 : 0
			if (long && s.L.longZonesUTCOnly && id !== 'Etc/UTC') {
				englishLong = englishLong || localeData('en').longZones
				if (metazone(id, ms) || englishLong[id]) {
					throw unsupported('A long time zone name in ' + s.locale, 'in English only, and UTC\'s')
				}
				return null
			}
			if (names[id] && names[id][kind]) return names[id][kind]
			const mz = metazone(id, ms), n = mz && names['meta:' + mz]
			return n && n[kind] || null
		}
		function fieldText(s, f, d, at, ms) {
			const L = s.L, n = f.s.length, c = f.s[0]
			switch (c) {
			case 'G':
				return L.eras[n === 5 ? 2 : n === 4 ? 1 : 0][d.year > 0 ? 1 : 0]
			case 'y': { // the year of the era: 1 BC, not 0
				const y = d.year > 0 ? d.year : 1 - d.year
				return n === 2 ? pad(y % 100, 2) : pad(y, n)
			}
			case 'M': case 'L':
				if (n < 3) return pad(d.month + 1, n)
				return (c === 'L' && L.standaloneMonths || L.months)[n === 5 ? 2 : n === 4 ? 0 : 1][d.month]
			case 'd':
				return pad(d.day, n)
			case 'E': case 'c': case 'e':
				if (n < 3 && c !== 'E') break
				return (c === 'c' && L.standaloneWeekdays || L.weekdays)[n === 5 ? 3 : n === 4 ? 0 : n === 6 ? 2 : 1][d.weekday]
			case 'B': { // the language's period of the day ("in the morning"), else AM or PM
				const rules = L.dayPeriodRules
				if (rules) {
					const exact = (!s.hasMinute || !d.minute) && (!s.hasSecond || !d.second)
					let period = d.hour === 0 && exact && rules.midnight ? 0 : d.hour === 12 && exact && rules.noon ? 1 : rules.hours[d.hour]
					const names = L.dayPeriods[n <= 3 ? 0 : n === 5 ? 2 : 1] // abbreviated, wide, narrow
					let text = period !== 0 && period < 10 ? names[period] : null
					if (!text && period < 2) {
						period = rules.hours[d.hour]
						text = names[period]
					}
					if (period < 10 && text) return text
				}
			}
			// falls through
			case 'a':
				return (n < 5 ? L.ampm : L.ampmNarrow)[d.hour < 12 ? 0 : 1]
			case 'h':
				return pad(d.hour % 12 || 12, n)
			case 'K':
				return pad(d.hour % 12, n)
			case 'H':
				return pad(d.hour, n)
			case 'k':
				return pad(d.hour || 24, n)
			case 'm':
				return pad(d.minute, n)
			case 's':
				return pad(d.second, n)
			case 'S': // left-justified
				return pad(n === 1 ? Math.floor(d.ms / 100) : n === 2 ? Math.floor(d.ms / 10) : d.ms, Math.min(n, 3)) + '0'.repeat(Math.max(n - 3, 0))
			case 'z': {
				const name = specificName(s, at, ms, n >= 4)
				return name !== null ? name : localizedGMT(L, at.off, n < 4)
			}
			case 'O':
				if (n === 1 || n === 4) return localizedGMT(L, at.off, n === 1)
			}
			throw unsupported('The pattern field ' + f.s)
		}
		const PART_TYPES = { G: 'era', y: 'year', M: 'month', L: 'month', d: 'day', E: 'weekday', c: 'weekday', e: 'weekday',
			a: 'dayPeriod', B: 'dayPeriod', h: 'hour', H: 'hour', K: 'hour', k: 'hour', m: 'minute', s: 'second', S: 'fractionalSecond',
			z: 'timeZoneName', O: 'timeZoneName' }
		function partsOf(s, date) {
			let ms = date === undefined ? Date.now() : Number(date)
			if (!isFinite(ms) || Math.abs(ms) > 8.64e15) throw new RangeError('Provided date is not in valid range.')
			ms = Math.trunc(ms) + 0
			const at = zoneAt(s.z, Math.floor(ms / 1000), ms)
			const d = civil(ms + at.off * 1000)
			const out = []
			for (const item of s.items) {
				const type = typeof item === 'string' ? 'literal' : PART_TYPES[item.s[0]]
				const value = typeof item === 'string' ? item : fieldText(s, item, d, at, ms)
				if (!value) continue
				const last = out[out.length - 1]
				if (type === 'literal' && last && last.type === 'literal') last.value += value
				else out.push({ type, value })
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
			for (const k of ['weekday', 'era', 'year', 'month', 'day', 'dayPeriod', 'hour', 'minute', 'second', 'fractionalSecondDigits']) {
				if (s.r[k] !== undefined) r[k] = s.r[k]
			}
			if (s.timeZoneName) r.timeZoneName = s.timeZoneName
			if (s.dateStyle) r.dateStyle = s.dateStyle
			if (s.timeStyle) r.timeStyle = s.timeStyle
			return r
		}
		Object.defineProperty(DateTimeFormat.prototype, Symbol.toStringTag, { value: 'Intl.DateTimeFormat', configurable: true })
		DateTimeFormat.supportedLocalesOf = function supportedLocalesOf(locales) {
			const list = locales === undefined ? [] : typeof locales === 'string' ? [locales] : Array.from(Object(locales))
			return [...new Set(list.map(parseTag).filter(t => icu().locales[availableLocale(t.base)]).map(t => t.tag))]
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
