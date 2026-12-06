// speedrun's JavaScript engine: QuickJS-ng (quickjs-ng/, v0.17.0) behind a small C API for
// the Odin host (host/js.odin). What scripts see is set up by prelude.js; this file creates
// the engine, hands prelude.js its natives (log, http, zone, localZone, intlData) and calls the
// object it returns.
// build.sh compiles it with QuickJS-ng into js/build/libspeedrunjs.a.
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#include "quickjs-ng/quickjs.h"

// A console line from a script.
typedef void (*sr_log_fn)(void *user, const char *msg, size_t len);
// An HTTP request as JSON; returns the reply as JSON, malloc'd and NUL-terminated.
typedef char *(*sr_http_fn)(void *user, const char *request, size_t len);

typedef struct sr_js {
	JSRuntime *rt;
	JSContext *ctx;
	JSValue api; // what prelude.js returns: {run, setEnv, setCopiedText}
	sr_log_fn log;
	sr_http_fn http;
	void *user;
	const char *intl; // js/intl/data.json, for intlData (the host's: not copied)
	size_t intl_len;
} sr_js;

static char *copy_out(const char *s, size_t len, size_t *out_len) {
	char *out = malloc(len + 1);
	if (!out) return NULL;
	memcpy(out, s, len);
	out[len] = 0;
	if (out_len) *out_len = len;
	return out;
}

// A value as text, malloc'd: String(value), or a placeholder when that throws.
static char *value_text(JSContext *ctx, JSValueConst v, size_t *out_len) {
	size_t len;
	const char *s = JS_ToCStringLen(ctx, &len, v);
	if (!s) {
		JS_FreeValue(ctx, JS_GetException(ctx));
		return copy_out("(a value that cannot be shown)", 30, out_len);
	}
	char *out = copy_out(s, len, out_len);
	JS_FreeCString(ctx, s);
	return out;
}

// The pending exception's message ("TypeError: not a function"), malloc'd.
static char *exception_text(JSContext *ctx, size_t *out_len) {
	JSValue ex = JS_GetException(ctx);
	char *out = value_text(ctx, ex, out_len);
	JS_FreeValue(ctx, ex);
	return out;
}

static JSValue native_log(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
	(void)this_val;
	sr_js *e = JS_GetContextOpaque(ctx);
	if (argc < 1) return JS_UNDEFINED;
	size_t len;
	const char *s = JS_ToCStringLen(ctx, &len, argv[0]);
	if (!s) return JS_EXCEPTION;
	e->log(e->user, s, len);
	JS_FreeCString(ctx, s);
	return JS_UNDEFINED;
}

static JSValue native_http(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
	(void)this_val;
	sr_js *e = JS_GetContextOpaque(ctx);
	if (argc < 1) return JS_ThrowTypeError(ctx, "http: no request");
	size_t len;
	const char *s = JS_ToCStringLen(ctx, &len, argv[0]);
	if (!s) return JS_EXCEPTION;
	char *reply = e->http(e->user, s, len);
	JS_FreeCString(ctx, s);
	if (!reply) return JS_ThrowInternalError(ctx, "http: no reply");
	JSValue v = JS_NewString(ctx, reply);
	free(reply);
	return v;
}

// Whether dir holds a tz database: a directory with UTC in it (or Etc/UTC).
static int zone_database(const char *dir) {
	char path[1100];
	struct stat st;
	snprintf(path, sizeof path, "%s/UTC", dir);
	if (stat(path, &st) == 0 && S_ISREG(st.st_mode)) return 1;
	snprintf(path, sizeof path, "%s/Etc/UTC", dir);
	return stat(path, &st) == 0 && S_ISREG(st.st_mode);
}

// A time zone from the system's tz database (TZDIR, else /usr/share/zoneinfo), for prelude.js's
// Intl.DateTimeFormat: {name, data}, the name as the database spells it and its TZif file as an
// ArrayBuffer; null when the database has no such zone; {missing: directory} when there is no
// database. A name matches in any case, as ICU's names do, on any file system: each of its parts
// is looked up in its directory's entries. Names are IANA ones (letters, digits, '/', '_', '-',
// '+'; no '.', so no '..'): nothing outside the database is read.
static JSValue native_zone(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
	(void)this_val;
	if (argc < 1) return JS_NULL;
	size_t n;
	const char *name = JS_ToCStringLen(ctx, &n, argv[0]);
	if (!name) return JS_EXCEPTION;
	int ok = n > 0 && n < 256 && strlen(name) == n && name[0] != '/'; // strlen: no NUL inside
	for (size_t i = 0; ok && i < n; i++) {
		char c = name[i];
		ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '/' || c == '_' ||
		     c == '-' || c == '+';
	}
	const char *dir = getenv("TZDIR");
	if (!dir || !*dir) dir = "/usr/share/zoneinfo";
	char path[1024], real[256];
	size_t plen = (size_t)snprintf(path, sizeof path, "%s", dir), rlen = 0;
	ok = ok && plen < sizeof path;
	// Each part of the name: the entry of its directory with that name, the same case first.
	for (const char *p = name; ok && *p;) {
		const char *slash = strchr(p, '/');
		size_t len = slash ? (size_t)(slash - p) : strlen(p);
		char found[256] = "";
		DIR *d = len ? opendir(path) : NULL;
		if (d) {
			for (struct dirent *e; (e = readdir(d));) {
				if (strlen(e->d_name) != len || strncasecmp(e->d_name, p, len) != 0) continue;
				memcpy(found, e->d_name, len + 1);
				if (strncmp(e->d_name, p, len) == 0) break;
			}
			closedir(d);
		}
		ok = found[0] && plen + 1 + len < sizeof path;
		if (ok) {
			plen += (size_t)snprintf(path + plen, sizeof path - plen, "/%s", found);
			rlen += (size_t)snprintf(real + rlen, sizeof real - rlen, "%s%s", rlen ? "/" : "", found);
			p += len + (slash ? 1 : 0);
		}
	}
	JSValue out = JS_NULL;
	struct stat st;
	FILE *f = ok && stat(path, &st) == 0 && S_ISREG(st.st_mode) ? fopen(path, "rb") : NULL;
	if (f) {
		enum { MAX = 1 << 20 }; // zone files are a few KB
		unsigned char *buf = malloc(MAX);
		size_t len = buf ? fread(buf, 1, MAX, f) : 0;
		if (len >= 44 && memcmp(buf, "TZif", 4) == 0) {
			out = JS_NewObject(ctx);
			JS_SetPropertyStr(ctx, out, "name", JS_NewStringLen(ctx, real, rlen));
			JS_SetPropertyStr(ctx, out, "data", JS_NewArrayBufferCopy(ctx, buf, len));
		}
		free(buf);
		fclose(f);
	} else if (!zone_database(dir)) {
		out = JS_NewObject(ctx);
		JS_SetPropertyStr(ctx, out, "missing", JS_NewString(ctx, dir));
	}
	JS_FreeCString(ctx, name);
	return out;
}

// This machine's time zone name, as the C library finds it: TZ ("Europe/Paris", ":Europe/Paris"
// or a path into the database), else the target of /etc/localtime; null when neither names one
// (the C library then uses UTC).
static JSValue native_local_zone(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
	(void)this_val, (void)argc, (void)argv;
	const char *tz = getenv("TZ");
	if (tz && *tz) {
		if (*tz == ':') tz++;
		const char *z = strstr(tz, "zoneinfo/");
		return JS_NewString(ctx, z ? z + 9 : tz);
	}
	char buf[1024];
	ssize_t n = readlink("/etc/localtime", buf, sizeof buf - 1);
	if (n <= 0) return JS_NULL;
	buf[n] = 0;
	const char *z = strstr(buf, "zoneinfo/");
	return z ? JS_NewString(ctx, z + 9) : JS_NULL;
}

// ICU's data for prelude.js's Intl (js/intl/data.json), read when a script first formats a date.
static JSValue native_intl_data(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv) {
	(void)this_val, (void)argc, (void)argv;
	sr_js *e = JS_GetContextOpaque(ctx);
	return JS_NewStringLen(ctx, e->intl ? e->intl : "", e->intl ? e->intl_len : 0);
}

void sr_js_free(sr_js *e) {
	if (!e) return;
	if (e->ctx) {
		JS_FreeValue(e->ctx, e->api);
		JS_FreeContext(e->ctx);
	}
	if (e->rt) JS_FreeRuntime(e->rt);
	free(e);
}

// A new engine with prelude.js evaluated; intl: js/intl/data.json, which must outlive it. NULL
// on failure, with *err (malloc'd) saying why.
sr_js *sr_js_new(const char *prelude, size_t prelude_len, const char *intl, size_t intl_len, const char *platform,
                 sr_log_fn log, sr_http_fn http, void *user, char **err) {
	*err = NULL;
	sr_js *e = calloc(1, sizeof *e);
	if (!e) return NULL;
	e->api = JS_UNDEFINED;
	e->log = log;
	e->http = http;
	e->user = user;
	e->intl = intl;
	e->intl_len = intl_len;
	e->rt = JS_NewRuntime();
	e->ctx = e->rt ? JS_NewContext(e->rt) : NULL;
	if (!e->ctx) {
		*err = copy_out("cannot create a JavaScript engine", 33, NULL);
		sr_js_free(e);
		return NULL;
	}
	JSContext *ctx = e->ctx;
	JS_SetContextOpaque(ctx, e);

	// JS_Eval needs its input NUL-terminated.
	char *src = copy_out(prelude, prelude_len, NULL);
	JSValue fn = JS_Eval(ctx, src, prelude_len, "prelude.js", JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_STRICT);
	free(src);
	if (JS_IsException(fn)) {
		*err = exception_text(ctx, NULL);
		sr_js_free(e);
		return NULL;
	}
	JSValue natives = JS_NewObject(ctx);
	JS_SetPropertyStr(ctx, natives, "log", JS_NewCFunction(ctx, native_log, "log", 1));
	JS_SetPropertyStr(ctx, natives, "http", JS_NewCFunction(ctx, native_http, "http", 1));
	JS_SetPropertyStr(ctx, natives, "zone", JS_NewCFunction(ctx, native_zone, "zone", 1));
	JS_SetPropertyStr(ctx, natives, "localZone", JS_NewCFunction(ctx, native_local_zone, "localZone", 0));
	JS_SetPropertyStr(ctx, natives, "intlData", JS_NewCFunction(ctx, native_intl_data, "intlData", 0));
	JS_SetPropertyStr(ctx, natives, "platform", JS_NewString(ctx, platform));
	e->api = JS_Call(ctx, fn, JS_UNDEFINED, 1, (JSValueConst *)&natives);
	JS_FreeValue(ctx, natives);
	JS_FreeValue(ctx, fn);
	if (JS_IsException(e->api)) {
		*err = exception_text(ctx, NULL);
		e->api = JS_UNDEFINED;
		sr_js_free(e);
		return NULL;
	}
	return e;
}

// Calls api[method](arg). *out (malloc'd, NUL-terminated) is String(result), or the error's
// message when the call threw (then returns 1; 0 otherwise). Promise jobs the call queued
// run before it returns.
int sr_js_call(sr_js *e, const char *method, const char *arg, size_t arg_len, char **out, size_t *out_len) {
	JSContext *ctx = e->ctx;
	JSValue fn = JS_GetPropertyStr(ctx, e->api, method);
	JSValue a = JS_NewStringLen(ctx, arg, arg_len);
	JSValue r = JS_Call(ctx, fn, e->api, 1, (JSValueConst *)&a);
	JS_FreeValue(ctx, a);
	JS_FreeValue(ctx, fn);
	int failed = JS_IsException(r);
	*out = failed ? exception_text(ctx, out_len) : value_text(ctx, r, out_len);
	JS_FreeValue(ctx, r);
	JSContext *job_ctx;
	while (JS_ExecutePendingJob(e->rt, &job_ctx) != 0) {
		if (JS_HasException(job_ctx)) JS_FreeValue(job_ctx, JS_GetException(job_ctx));
	}
	return failed;
}

void sr_js_free_text(char *s) {
	free(s);
}
