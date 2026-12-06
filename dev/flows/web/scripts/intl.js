// Dates in time zones and locales, as Maestro's GraalJS (24.2, ICU 76) formats them (issue #32):
// each expected value is its output, narrow no-break spaces (U+202F) included.
// Each line is [what, expected, actual]; the flow checks output.intl is empty.
const at = (s) => new Date(s)
const checks = [
  ['typeof Intl', 'object', typeof Intl],
  ['toLocaleString New York', '12/3/2026, 2:00:00 PM',
    at('2026-12-03T19:00:00Z').toLocaleString('en-US', { timeZone: 'America/New_York' })],
  ['toLocaleDateString en-CA Tokyo', '2026-12-04',
    at('2026-12-03T23:30:00Z').toLocaleDateString('en-CA', { timeZone: 'Asia/Tokyo' })],
  ['toLocaleTimeString en-GB London summer', '15:30:00',
    at('2026-07-01T14:30:00Z').toLocaleTimeString('en-GB', { timeZone: 'Europe/London' })],
  ['DST: before the spring change', '3/8/2026, 1:59:59 AM',
    at('2026-03-08T06:59:59Z').toLocaleString('en-US', { timeZone: 'America/New_York' })],
  ['DST: after the spring change', '3/8/2026, 3:00:00 AM',
    at('2026-03-08T07:00:00Z').toLocaleString('en-US', { timeZone: 'America/New_York' })],
  ['southern hemisphere', '1/15/2026, 11:00:00 PM',
    at('2026-01-15T12:00:00Z').toLocaleString('en-US', { timeZone: 'Australia/Sydney' })],
  ['half-hour zone', '12/3/2026, 7:00:00 PM',
    at('2026-12-03T13:30:00Z').toLocaleString('en-US', { timeZone: 'Asia/Kolkata' })],
  ['UTC', '12/3/2026, 7:00:00 PM',
    at('2026-12-03T19:00:00Z').toLocaleString('en-US', { timeZone: 'UTC' })],
  ['formatToParts', 'hour=2 literal=: minute=00 literal=  dayPeriod=PM',
    new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', hour: 'numeric', minute: '2-digit' })
      .formatToParts(at('2026-12-03T19:00:00Z')).map(p => p.type + '=' + p.value).join(' ')],
  ['formatToParts read back as a date', '2026-12-03T14:00:00.000Z',
    (() => {
      const p = {}
      for (const x of new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', year: 'numeric', month: '2-digit',
        day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hour12: false }).formatToParts(at('2026-12-03T19:00:00Z'))) p[x.type] = +x.value
      return new Date(Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second)).toISOString()
    })()],
  ['long date with weekday', 'Thursday, December 3, 2026',
    new Intl.DateTimeFormat('en-US', { timeZone: 'America/Los_Angeles', dateStyle: 'full' }).format(at('2026-12-03T19:00:00Z'))],
  ['short zone name', '12/3/2026, 11:00 AM PST',
    at('2026-12-03T19:00:00Z').toLocaleString('en-US', { timeZone: 'America/Los_Angeles', year: 'numeric', month: 'numeric', day: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' })],
  ['shortOffset', '12/4/2026, 12:30:00 AM GMT+5:30',
    at('2026-12-03T19:00:00Z').toLocaleString('en-US', { timeZone: 'Asia/Kolkata', timeZoneName: 'shortOffset' })],
  ['en-GB day and month', '03/12',
    at('2026-12-03T19:00:00Z').toLocaleDateString('en-GB', { timeZone: 'UTC', day: '2-digit', month: '2-digit' })],
  ['resolvedOptions', 'Europe/Paris',
    new Intl.DateTimeFormat('en-US', { timeZone: 'Europe/Paris' }).resolvedOptions().timeZone],
  ['zone name in any case', 'America/New_York 2 PM EST',
    (() => {
      const f = new Intl.DateTimeFormat('en-US', { timeZone: 'america/new_york', hour: 'numeric', timeZoneName: 'short' })
      return f.resolvedOptions().timeZone + ' ' + f.format(at('2026-12-03T19:00:00Z'))
    })()],
  ['hourCycle h23', '00:05',
    new Intl.DateTimeFormat('en-US', { timeZone: 'UTC', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).format(at('2026-12-03T00:05:00Z'))],
  ['the local time is Date\'s', 'true',
    String(new Intl.DateTimeFormat(undefined, { hour: 'numeric', hourCycle: 'h23' }).format(at('2026-07-01T09:30:00Z')) ===
      String(at('2026-07-01T09:30:00Z').getHours()).padStart(2, '0'))],
  // Other locales
  ['fr-FR full date and short time', 'jeudi 3 décembre 2026 à 20:05',
    at('2026-12-03T19:05:09Z').toLocaleString('fr-FR', { timeZone: 'Europe/Paris', dateStyle: 'full', timeStyle: 'short' })],
  ['de-DE long date with weekday', 'Donnerstag, 3. Dezember 2026',
    at('2026-12-03T19:05:09Z').toLocaleDateString('de-DE', { timeZone: 'Europe/Berlin', weekday: 'long', year: 'numeric', month: 'long', day: 'numeric' })],
  ['de-DE long time and its zone', '20:05:09 MEZ',
    at('2026-12-03T19:05:09Z').toLocaleTimeString('de-DE', { timeZone: 'Europe/Berlin', timeStyle: 'long' })],
  ['es-ES day, month and year', '3 de diciembre de 2026',
    at('2026-12-03T19:05:09Z').toLocaleDateString('es-ES', { timeZone: 'Europe/Madrid', day: 'numeric', month: 'long', year: 'numeric' })],
  ['pt-BR date', '03/12/2026',
    at('2026-12-03T19:05:09Z').toLocaleDateString('pt-BR', { timeZone: 'America/Sao_Paulo' })],
  ['it-IT hour and minute', '20:05',
    at('2026-12-03T19:05:09Z').toLocaleTimeString('it-IT', { timeZone: 'Europe/Rome', hour: '2-digit', minute: '2-digit' })],
  ['nl-NL medium date', '3 dec 2026',
    new Intl.DateTimeFormat('nl-NL', { timeZone: 'Europe/Amsterdam', dateStyle: 'medium' }).format(at('2026-12-03T19:05:09Z'))],
  ['ru: a month with a day, and alone', '3 декабря | декабрь 2026\u202fг.',
    at('2026-12-03T19:05:09Z').toLocaleDateString('ru-RU', { timeZone: 'Europe/Moscow', day: 'numeric', month: 'long' }) + ' | ' +
    at('2026-12-03T19:05:09Z').toLocaleDateString('ru-RU', { timeZone: 'Europe/Moscow', month: 'long', year: 'numeric' })],
  ['ja-JP long date', '2026年12月4日',
    at('2026-12-03T19:05:09Z').toLocaleDateString('ja-JP', { timeZone: 'Asia/Tokyo', dateStyle: 'long' })],
  ['zh-TW short time (a period of the day)', '凌晨3:05',
    at('2026-12-03T19:05:09Z').toLocaleTimeString('zh-TW', { timeZone: 'Asia/Taipei', timeStyle: 'short' })],
  ['en-GB long date and time', '3 December 2026 at 19:05:09 GMT',
    at('2026-12-03T19:05:09Z').toLocaleString('en-GB', { timeZone: 'Europe/London', dateStyle: 'long', timeStyle: 'long' })],
  ['fr-CA hour and minute', '14 h 05',
    at('2026-12-03T19:05:09Z').toLocaleTimeString('fr-CA', { timeZone: 'America/Toronto', hour: 'numeric', minute: '2-digit' })],
  ['formatToParts fr', 'weekday=jeu. literal=  day=3 literal=  month=déc.',
    new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', weekday: 'short', day: 'numeric', month: 'short' })
    .formatToParts(at('2026-12-03T19:05:09Z')).map(p => p.type + '=' + p.value).join(' ')],
  ['a locale ICU has not: its language\'s', 'fr',
    new Intl.DateTimeFormat('fr-US').resolvedOptions().locale],
  ['a list: its first locale ICU has', 'Dezember',
    at('2026-12-03T19:05:09Z').toLocaleDateString(['xx', 'de-DE', 'en-US'], { timeZone: 'UTC', month: 'long' })],
  ['hour cycle in the tag', '7:05\u202fPM',
    new Intl.DateTimeFormat('de-DE-u-hc-h12', { timeZone: 'UTC', hour: 'numeric', minute: '2-digit' }).format(at('2026-12-03T19:05:09Z'))],
  ['era', '44 BC',
    at('-000043-03-15T12:00:00Z').toLocaleDateString('en-US', { timeZone: 'UTC', year: 'numeric', era: 'short' })],
  ['dayPeriod', '7 in the evening',
    at('2026-12-03T19:05:09Z').toLocaleTimeString('en-US', { timeZone: 'UTC', hour: 'numeric', dayPeriod: 'long' })],
  ['unknown time zone throws RangeError', 'RangeError',
    (() => { try { new Intl.DateTimeFormat('en-US', { timeZone: 'Mars/Olympus' }); return 'no error' } catch (e) { return e.name } })()],
]
output.intl = checks.filter(c => c[1] !== c[2]).map(c => c[0] + ': expected "' + c[1] + '", got "' + c[2] + '"').join('; ')
if (output.intl) console.log('Intl mismatches: ' + output.intl)
