// Dates in a time zone, as Maestro's GraalJS (24.2, ICU 76) formats them (issue #32): each
// expected value is its output, a narrow no-break space ( ) before AM and PM included.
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
  ['unknown time zone throws RangeError', 'RangeError',
    (() => { try { new Intl.DateTimeFormat('en-US', { timeZone: 'Mars/Olympus' }); return 'no error' } catch (e) { return e.name } })()],
]
output.intl = checks.filter(c => c[1] !== c[2]).map(c => c[0] + ': expected "' + c[1] + '", got "' + c[2] + '"').join('; ')
if (output.intl) console.log('Intl mismatches: ' + output.intl)
