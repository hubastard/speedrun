// Writes host/js/intl/data.json: the ICU data prelude.js's Intl.DateTimeFormat formats with, read
// from ICU4J (dev/intl/generate.sh runs it with the ICU version below). For each locale ICU has
// in the languages below (and that uses Latin digits and the Gregorian calendar by default): the
// date pattern generator's patterns and settings (DateTimePatternGenerator's own tables, read by
// reflection, so prelude.js picks patterns as ICU does), the date and time style patterns, the
// names of months, weekdays, eras and AM/PM, and time zone names and GMT formats. Also: every
// locale ICU has (to pick a locale as ICU would and refuse one it has and this does not), ICU's
// time zone IDs and their canonical IDs, and the time zones' metazones. Long time zone names are
// English only.
import com.ibm.icu.text.DateFormat;
import com.ibm.icu.text.DateFormatSymbols;
import com.ibm.icu.text.DateTimePatternGenerator;
import com.ibm.icu.text.NumberingSystem;
import com.ibm.icu.text.SimpleDateFormat;
import com.ibm.icu.text.TimeZoneFormat;
import com.ibm.icu.text.TimeZoneNames;
import com.ibm.icu.util.Calendar;
import com.ibm.icu.util.TimeZone;
import com.ibm.icu.util.ULocale;
import com.ibm.icu.util.UResourceBundle;
import com.ibm.icu.util.VersionInfo;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;

public class IntlData {
    static final String ICU_VERSION = "76.1";

    // The languages whose locales get data.
    static final Set<String> LANGUAGES = new LinkedHashSet<>(Arrays.asList((
        "en fr de es it pt nl sv da nb no nn fi pl cs sk hu ro el tr ru uk bg hr sr sl et lv lt ca " +
        "ja zh ko vi id ms hi he").split(" ")));
    // DateTimePatternGenerator's fields that no option asks for (quarter, weeks, day of year,
    // day of week in month): a pattern with one is never the best, so it is left out.
    static final int UNUSED_FIELDS = (1 << 2) | (1 << 4) | (1 << 5) | (1 << 8) | (1 << 9);

    public static void main(String[] args) throws Exception {
        if (!VersionInfo.ICU_VERSION.toString().startsWith(ICU_VERSION)) {
            throw new IllegalStateException("ICU " + VersionInfo.ICU_VERSION + ", not " + ICU_VERSION);
        }
        Path out = Path.of(args[0]);

        // Every locale ICU has, as GraalJS lists them: each one, and without its script.
        TreeSet<String> available = new TreeSet<>();
        for (ULocale ul : ULocale.getAvailableLocales()) {
            available.add(ul.toLocale().toLanguageTag());
            if (!ul.getScript().isEmpty()) {
                available.add(new Locale.Builder().setLanguage(ul.getLanguage()).setRegion(ul.getCountry()).build().toLanguageTag());
            }
        }

        // The locales with data, and what they share: a locale's data is stored as its
        // differences from its language's (when that has data).
        Map<String, Map<String, Object>> full = new LinkedHashMap<>();
        for (String tag : available) {
            Locale loc = Locale.forLanguageTag(tag);
            if (!LANGUAGES.contains(loc.getLanguage())) continue;
            if (!NumberingSystem.getInstance(loc).getName().equals("latn")) continue;
            if (!Calendar.getInstance(loc).getType().equals("gregorian")) continue;
            full.put(tag, localeData(loc));
        }
        // Each locale's data as its differences from an earlier one of its language (fewer
        // subtags first): the one that leaves the least.
        Map<String, String> locales = new TreeMap<>();
        List<String> order = new ArrayList<>(full.keySet());
        order.sort(Comparator.comparingInt((String t) -> t.split("-").length).thenComparing(t -> t));
        for (int i = 0; i < order.size(); i++) {
            String tag = order.get(i), lang = Locale.forLanguageTag(tag).getLanguage();
            String best = json(full.get(tag)), base = null;
            for (int j = 0; j < i; j++) {
                String other = order.get(j);
                if (!Locale.forLanguageTag(other).getLanguage().equals(lang)) continue;
                Map<String, Object> d = diff(full.get(other), full.get(tag));
                d.put("base", other);
                String text = json(d);
                if (text.length() < best.length()) {
                    best = text;
                    base = other;
                }
            }
            locales.put(tag, best);
        }

        // Time zones: ICU's IDs (by their upper case, as GraalJS looks them up) -> [the ID,
        // its canonical ID] (just the ID when the same); the canonical zones' metazones,
        // [metazone, from, to] (seconds since the epoch; from 1970 and to 9999 left out).
        Map<String, Object> zones = new TreeMap<>();
        for (String id : TimeZone.getAvailableIDs()) {
            String canonical = TimeZone.getCanonicalID(id);
            if ("Etc/UTC".equals(canonical) || "Etc/GMT".equals(canonical)) canonical = "UTC";
            zones.put(id, id.equals(canonical) ? 1 : canonical);
        }
        Map<String, Object> meta = new TreeMap<>();
        UResourceBundle info = UResourceBundle.getBundleInstance("com/ibm/icu/impl/data/icudata", "metaZones", TimeZone.class.getClassLoader()).get("metazoneInfo");
        for (int i = 0; i < info.getSize(); i++) {
            UResourceBundle zone = info.get(i);
            List<Object> maps = new ArrayList<>();
            for (int j = 0; j < zone.getSize(); j++) {
                UResourceBundle mz = zone.get(j);
                List<Object> m = new ArrayList<>();
                m.add(mz.getString(0));
                if (mz.getSize() == 3) {
                    m.add(seconds(mz.getString(1)));
                    m.add(seconds(mz.getString(2)));
                }
                maps.add(m);
            }
            meta.put(zone.getKey().replace(':', '/'), maps);
        }

        Map<String, Object> top = new LinkedHashMap<>();
        top.put("icu", ICU_VERSION);
        top.put("available", new ArrayList<>(available));
        top.put("zones", zones);
        top.put("meta", meta);
        top.put("locales", locales);
        Files.writeString(out, json(top) + "\n", StandardCharsets.UTF_8);
        System.err.println(out + ": " + Files.size(out) + " bytes, " + locales.size() + " locales");
    }

    static Map<String, Object> localeData(Locale loc) throws Exception {
        Map<String, Object> d = new LinkedHashMap<>();
        ULocale ul = ULocale.forLocale(loc);

        // The pattern generator: its patterns in its own order (skeleton -> pattern, or
        // [pattern] for one whose skeleton was derived from it), and its settings.
        DateTimePatternGenerator g = DateTimePatternGenerator.getInstance(loc);
        d.put("hc", String.valueOf(g.getDefaultHourFormatChar()));
        Map<String, Object> patterns = new LinkedHashMap<>();
        TreeMap<?, ?> s2p = (TreeMap<?, ?>) get(g, "skeleton2pattern");
        for (Map.Entry<?, ?> e : s2p.entrySet()) {
            Object matcher = e.getKey();
            int[] type = (int[]) get(matcher, "type");
            int mask = 0;
            for (int i = 0; i < type.length; i++) if (type[i] != 0) mask |= 1 << i;
            if ((mask & UNUSED_FIELDS) != 0) continue;
            Object original = get(matcher, "original");
            Method toString = original.getClass().getDeclaredMethod("toString", boolean.class);
            toString.setAccessible(true);
            String skeleton = (String) toString.invoke(original, false);
            String pattern = (String) get(e.getValue(), "pattern");
            boolean specified = (Boolean) get(e.getValue(), "skeletonWasSpecified");
            patterns.put(skeleton, specified ? pattern : List.of(pattern));
        }
        d.put("dtpg", patterns);
        d.put("dt", Arrays.asList((String[]) get(g, "dateTimeFormats")));
        List<String> append = new ArrayList<>(Arrays.asList((String[]) get(g, "appendItemFormats")));
        List<String> names = new ArrayList<>();
        for (String[] n : (String[][]) get(g, "fieldDisplayNames")) names.add(n[0]); // wide
        for (int i = 0; i < 16; i++) {
            if ((UNUSED_FIELDS & (1 << i)) != 0) {
                append.set(i, "");
                names.set(i, "");
            }
        }
        d.put("append", append);
        d.put("names", names);
        d.put("decimal", g.getDecimal());

        // dateStyle and timeStyle: full, long, medium, short; both: [date][time].
        List<String> ds = new ArrayList<>(), ts = new ArrayList<>(), dts = new ArrayList<>();
        for (int i = DateFormat.FULL; i <= DateFormat.SHORT; i++) {
            ds.add(((SimpleDateFormat) DateFormat.getDateInstance(i, loc)).toPattern());
            ts.add(((SimpleDateFormat) DateFormat.getTimeInstance(i, loc)).toPattern());
            for (int j = DateFormat.FULL; j <= DateFormat.SHORT; j++) {
                dts.add(((SimpleDateFormat) DateFormat.getDateTimeInstance(i, j, loc)).toPattern());
            }
        }
        d.put("dateStyles", ds);
        d.put("timeStyles", ts);
        // Both: the pattern generator's date-time pattern for the date style, as prelude.js
        // puts them together.
        String[] glue = (String[]) get(g, "dateTimeFormats");
        for (int i = 0; i < 4; i++) {
            for (int j = 0; j < 4; j++) {
                String joined = com.ibm.icu.impl.SimpleFormatterImpl.formatRawPattern(glue[i], 2, 2, ts.get(j), ds.get(i));
                if (!joined.equals(dts.get(i * 4 + j))) {
                    throw new IllegalStateException(loc + ": " + dts.get(i * 4 + j) + " is not " + joined);
                }
            }
        }

        // Names. Weekdays from Sunday.
        DateFormatSymbols sym = new DateFormatSymbols(ul);
        int[] widths = {DateFormatSymbols.WIDE, DateFormatSymbols.ABBREVIATED, DateFormatSymbols.NARROW};
        int[] dayWidths = {DateFormatSymbols.WIDE, DateFormatSymbols.ABBREVIATED, DateFormatSymbols.SHORT, DateFormatSymbols.NARROW};
        for (int ctx = 0; ctx < 2; ctx++) {
            int context = ctx == 0 ? DateFormatSymbols.FORMAT : DateFormatSymbols.STANDALONE;
            List<Object> months = new ArrayList<>(), days = new ArrayList<>();
            for (int w : widths) months.add(Arrays.asList(Arrays.copyOf(sym.getMonths(context, w), 12)));
            for (int w : dayWidths) days.add(Arrays.asList(Arrays.copyOfRange(sym.getWeekdays(context, w), 1, 8)));
            if (ctx == 0 || !months.equals(d.get("months"))) d.put(ctx == 0 ? "months" : "standaloneMonths", months);
            if (ctx == 0 || !days.equals(d.get("weekdays"))) d.put(ctx == 0 ? "weekdays" : "standaloneWeekdays", days);
        }
        d.put("ampm", Arrays.asList((String[]) get(sym, "ampms")));
        d.put("ampmNarrow", Arrays.asList((String[]) get(sym, "ampmsNarrow")));
        d.put("eras", List.of(Arrays.asList(sym.getEras()), Arrays.asList(sym.getEraNames()), Arrays.asList(sym.getNarrowEras())));
        // Flexible day periods (B): the names [abbreviated, wide, narrow] by DayPeriodRules'
        // periods (midnight, noon, morning1 ... night2), and the language's rules: each hour's
        // period, and whether it has midnight and noon.
        List<Object> periods = new ArrayList<>();
        for (String f : new String[] {"abbreviatedDayPeriods", "wideDayPeriods", "narrowDayPeriods"}) periods.add(Arrays.asList((String[]) get(sym, f)));
        d.put("dayPeriods", periods);
        com.ibm.icu.impl.DayPeriodRules rules = com.ibm.icu.impl.DayPeriodRules.getInstance(ul);
        if (rules != null) {
            List<Object> hours = new ArrayList<>();
            for (int h = 0; h < 24; h++) hours.add(rules.getDayPeriodForHour(h).ordinal());
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("hours", hours);
            r.put("midnight", rules.hasMidnight());
            r.put("noon", rules.hasNoon());
            d.put("dayPeriodRules", r);
        }

        // Time zones: the localized GMT format, and names (metazones' as "meta:Europe_Central",
        // zones' own by ID): short and long, [standard, daylight].
        TimeZoneFormat tzf = TimeZoneFormat.getInstance(ul);
        d.put("gmt", tzf.getGMTPattern());
        d.put("gmtZero", tzf.getGMTZeroFormat());
        List<String> offsets = new ArrayList<>();
        for (TimeZoneFormat.GMTOffsetPatternType t : TimeZoneFormat.GMTOffsetPatternType.values()) offsets.add(t + "=" + tzf.getGMTOffsetPattern(t));
        d.put("gmtOffsets", offsets);
        TimeZoneNames tzn = TimeZoneNames.getInstance(ul);
        // Long names in English only (and UTC's): in every language, they would be most of the data.
        boolean english = loc.getLanguage().equals("en");
        Map<String, Object> shortNames = new TreeMap<>(), longNames = new TreeMap<>();
        for (String mz : tzn.getAvailableMetaZoneIDs()) {
            names(shortNames, "meta:" + mz, tzn.getMetaZoneDisplayName(mz, TimeZoneNames.NameType.SHORT_STANDARD), tzn.getMetaZoneDisplayName(mz, TimeZoneNames.NameType.SHORT_DAYLIGHT));
            if (english) names(longNames, "meta:" + mz, tzn.getMetaZoneDisplayName(mz, TimeZoneNames.NameType.LONG_STANDARD), tzn.getMetaZoneDisplayName(mz, TimeZoneNames.NameType.LONG_DAYLIGHT));
        }
        for (String id : TimeZone.getAvailableIDs(TimeZone.SystemTimeZoneType.CANONICAL, null, null)) {
            names(shortNames, id, tzn.getTimeZoneDisplayName(id, TimeZoneNames.NameType.SHORT_STANDARD), tzn.getTimeZoneDisplayName(id, TimeZoneNames.NameType.SHORT_DAYLIGHT));
            if (english || id.equals("Etc/UTC")) names(longNames, id, tzn.getTimeZoneDisplayName(id, TimeZoneNames.NameType.LONG_STANDARD), tzn.getTimeZoneDisplayName(id, TimeZoneNames.NameType.LONG_DAYLIGHT));
        }
        d.put("shortZones", shortNames);
        d.put("longZones", longNames);
        if (!english) d.put("longZonesUTCOnly", true);
        return d;
    }

    static void names(Map<String, Object> to, String key, String standard, String daylight) {
        if (standard == null && daylight == null) return;
        to.put(key, Arrays.asList(standard, daylight));
    }

    // "1970-01-01 00:00" (UTC) -> seconds since the epoch.
    static long seconds(String s) {
        java.time.LocalDateTime t = java.time.LocalDateTime.parse(s.replace(' ', 'T'));
        return t.toEpochSecond(java.time.ZoneOffset.UTC);
    }

    // What of b differs from a: keys whose values differ (maps: their differing keys), null for
    // a key b has not.
    @SuppressWarnings("unchecked")
    static Map<String, Object> diff(Map<String, Object> a, Map<String, Object> b) {
        Map<String, Object> d = new LinkedHashMap<>();
        for (Map.Entry<String, Object> e : b.entrySet()) {
            Object av = a.get(e.getKey()), bv = e.getValue();
            if (Objects.equals(av, bv)) continue;
            if (av instanceof Map && bv instanceof Map) {
                Map<String, Object> am = (Map<String, Object>) av, bm = (Map<String, Object>) bv, dm = new LinkedHashMap<>();
                for (Map.Entry<String, Object> x : bm.entrySet()) {
                    if (!Objects.equals(am.get(x.getKey()), x.getValue())) dm.put(x.getKey(), x.getValue());
                }
                for (String k : am.keySet()) if (!bm.containsKey(k)) dm.put(k, null);
                d.put(e.getKey(), Collections.singletonMap("diff", dm));
            } else {
                d.put(e.getKey(), bv);
            }
        }
        for (String k : a.keySet()) if (!b.containsKey(k)) d.put(k, null);
        return d;
    }

    static Object get(Object o, String name) throws Exception {
        for (Class<?> c = o.getClass(); c != null; c = c.getSuperclass()) {
            try {
                Field f = c.getDeclaredField(name);
                f.setAccessible(true);
                return f.get(o);
            } catch (NoSuchFieldException e) {
                // the superclass's
            }
        }
        throw new NoSuchFieldException(name);
    }

    // JSON, without a library.
    @SuppressWarnings("unchecked")
    static String json(Object o) {
        StringBuilder sb = new StringBuilder();
        if (o == null) sb.append("null");
        else if (o instanceof String) quote(sb, (String) o);
        else if (o instanceof Number || o instanceof Boolean) sb.append(o);
        else if (o instanceof Map) {
            sb.append('{');
            boolean first = true;
            for (Map.Entry<String, Object> e : ((Map<String, Object>) o).entrySet()) {
                if (!first) sb.append(',');
                first = false;
                quote(sb, e.getKey());
                sb.append(':').append(json(e.getValue()));
            }
            sb.append('}');
        } else if (o instanceof List) {
            sb.append('[');
            boolean first = true;
            for (Object x : (List<Object>) o) {
                if (!first) sb.append(',');
                first = false;
                sb.append(json(x));
            }
            sb.append(']');
        } else throw new IllegalArgumentException(o.getClass().toString());
        return sb.toString();
    }

    static void quote(StringBuilder sb, String s) {
        sb.append('"');
        for (char c : s.toCharArray()) {
            if (c == '"' || c == '\\') sb.append('\\').append(c);
            else if (c < 0x20) sb.append(String.format("\\u%04x", (int) c));
            else sb.append(c);
        }
        sb.append('"');
    }
}
