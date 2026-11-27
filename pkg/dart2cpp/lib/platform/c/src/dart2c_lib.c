/* dart2c_lib.c — Promise、字符串方法、调度器。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
static void d2c_promise_ready(Promise* p);
static void d2c_arm_exit(void);
static void d2c_listen_catch(Promise* src, AnyGC* cb, Promise* next);
static void promise_gc_mark(AnyGC* obj, int flag) {
    d2c_mark_dval(((Promise*)obj)->value, flag);
    d2c_mark_child(((Promise*)obj)->errorObj, flag);
}

static bool d2c_is_str_box(AnyGC* error) {
    return error != NULL && (error->classInfo == &DBoxStr_classInfo || error->classInfo == &StringBox_classInfo);
}

/* 失败的 Promise：异步 catch 传进来的是文本，以当前异常状态为准；显式传对象则用该对象。 */
static void promise_fail(Promise* p, AnyGC* error) {
    if (p == NULL) return;
    int was = p->done || p->failed;
    p->failed = 1;
    p->done = 1;
    p->errorObj = (error == NULL || d2c_is_str_box(error)) && g_ex_kind != DART_EX_NONE ? d2c_ex_capture() : error;
    p->error = p->errorObj ? d2c_obj_to_string(p->errorObj) : string_lit("async error");
    if (!was) d2c_promise_ready(p);
}
static const ClassInfo Promise_info = {
    .typeId = 11, .typeName = "Promise", .destroy = gc_destroy_free, .gcMark = promise_gc_mark,
};

Promise* promise_new(void) {
    return (Promise*)gc_alloc(sizeof(Promise), &Promise_info);
}
void promise_complete(Promise* p, AnyGC* value) {
    if (p == NULL) return;
    int was = p->done || p->failed;
    p->done = 1;
    p->value = value ? unbox_val(value) : dval_null();
    if (!was) d2c_promise_ready(p);
}
void promise_complete_exception(Promise* p, AnyGC* error) {
    if (p == NULL) return;
    promise_fail(p, error);
}

AnyGC* _async_error = NULL;

String string_id(String s) { return s; }

DVal dval_from_ptr(void* p) { return p == NULL ? dval_null() : unbox_val((AnyGC*)p); }

String dval_as_str(DVal v) {
    switch (v.kind) {
        case 1: return int_to_string(v.as.i64);
        case 2: return double_to_string(v.as.f64);
        case 3: return bool_to_string(v.as.b);
        case 4: return v.as.str;
        case 5: return object_to_string_ptr(v.as.obj);
        default: return string_lit("null");
    }
}

AnyGC* dval_box(DVal v) {
    switch (v.kind) {
        case 1: return _box_i64_impl(v.as.i64);
        case 2: return _box_f64_impl(v.as.f64);
        case 3: return _box_bool_impl(v.as.b);
        case 4: return _box_str_impl(v.as.str);
        case 5: return v.as.obj;
        default: return NULL;
    }
}
AnyGC* _box_from_int(int v) { return _box_i64_impl(v); }

String int_to_string(int64_t v) {
    if (v == D2C_NULL_I64) return string_lit("null");
    char buf[24];
    char* p = buf + sizeof(buf);
    uint64_t u = v < 0 ? (uint64_t)0 - (uint64_t)v : (uint64_t)v;
    *--p = '\0';
    do { *--p = (char)('0' + u % 10); u /= 10; } while (u != 0);
    if (v < 0) *--p = '-';
    return string_intern_c_str(p);
}
String int_to_string32(int v) { return int_to_string(v); }

/* Dart 的 double.toString：能回读的最短十进制；整数值补 ".0"；
   十进制指数 < -6 或 >= 21 时用 "1.5e-7" / "1e+21" 形式。 */
String double_to_string(double v) {
    if (d2c_isnull_f64(v)) return string_lit("null");
    if (v != v) return string_lit("NaN");
    if (v > DBL_MAX) return string_lit("Infinity");
    if (v < -DBL_MAX) return string_lit("-Infinity");
    if (v == 0) return string_lit(1.0 / v < 0 ? "-0.0" : "0.0");
    char e[40];
    for (int prec = 0; prec < 17; prec++) {
        snprintf(e, sizeof e, "%.*e", prec, v);
        if (strtod(e, NULL) == v) break;
    }
    /* e = [-]d[.ddd]e(+|-)XX */
    const char* s = e;
    bool neg = *s == '-';
    if (neg) s++;
    char digits[20];
    int nd = 0;
    for (; *s != 'e'; s++) if (*s != '.') digits[nd++] = *s;
    int exp10 = (int)strtol(s + 1, NULL, 10);
    while (nd > 1 && digits[nd - 1] == '0') nd--;

    char out[48];
    int at = 0;
    if (neg) out[at++] = '-';
    if (exp10 >= 21 || exp10 < -6) {
        out[at++] = digits[0];
        if (nd > 1) {
            out[at++] = '.';
            for (int i = 1; i < nd; i++) out[at++] = digits[i];
        }
        at += snprintf(out + at, sizeof out - (size_t)at, "e%c%d", exp10 < 0 ? '-' : '+', exp10 < 0 ? -exp10 : exp10);
    } else if (exp10 >= 0) {
        for (int i = 0; i <= exp10; i++) out[at++] = i < nd ? digits[i] : '0';
        out[at++] = '.';
        if (nd > exp10 + 1) {
            for (int i = exp10 + 1; i < nd; i++) out[at++] = digits[i];
        } else {
            out[at++] = '0';
        }
        out[at] = '\0';
    } else {
        out[at++] = '0';
        out[at++] = '.';
        for (int i = -1; i > exp10; i--) out[at++] = '0';
        for (int i = 0; i < nd; i++) out[at++] = digits[i];
        out[at] = '\0';
    }
    return string_intern_c_str(out);
}
String bool_to_string(bool v) { return string_lit(v ? "true" : "false"); }
String string_from_c_str(const char* s) { return string_intern_c_str(s == NULL ? "" : s); }
String object_to_string_ptr(void* p) {
    if (p == NULL) return string_lit("null");
    AnyGC* o = (AnyGC*)p;
    const ClassInfo* ci = o->classInfo;
    if (ci == NULL) return string_lit("null");
    if (ci->toString != NULL) return ci->toString(o);
    DVal v = unbox_val(o);
    if (v.kind != 5) return dval_as_str(v);
    String parts[3] = {string_lit("Instance of '"), string_intern_c_str(ci->typeName), string_lit("'")};
    return string_plus_n(3, parts);
}
String object_to_string_value(DVal v) { return dval_as_str(v); }

void print_int(int64_t v) { print_string(int_to_string(v)); }
void print_int32(int v) { print_string(int_to_string32(v)); }
void print_double(double v) { print_string(double_to_string(v)); }
void print_bool(bool v) { print_string(bool_to_string(v)); }
void print_value(DVal v) { print_string(dval_as_str(v)); }
void print_object(void* p) { print_string(object_to_string_ptr(p)); }
void print_cstr(const char* s) { print_string(string_from_c_str(s)); }

bool string_is_empty(String s) { return s.entry == NULL || s.entry->length == 0; }
int64_t string_length(String s) { return s.entry == NULL ? 0 : (int64_t)s.entry->length; }
int string_code_unit(String s, int64_t i) {
    if (s.entry == NULL || i < 0 || (size_t)i >= s.entry->length) return 0;
    return (unsigned char)s.entry->data[i];
}
String string_from_char(int c) {
    char buf[1] = {(char)c};
    return dstr_intern(buf, 1);
}
String string_from_bytes(const char* p, size_t n) {
    if (p == NULL || n == 0) return string_lit("");
    return dstr_intern(p, n);
}
int64_t string_index_of(String s, String sub) {
    const char* h = string_chars(s);
    const char* n = string_chars(sub);
    const char* at = strstr(h, n);
    if (at == NULL) return -1;
    return (int64_t)(at - h);
}
String string_substring_len(String s, int64_t start, int64_t len) {
    if (s.entry == NULL || start < 0 || len <= 0) return string_lit("");
    if ((size_t)start >= s.entry->length) return string_lit("");
    size_t n = (size_t)len;
    if ((size_t)start + n > s.entry->length) n = s.entry->length - (size_t)start;
    return dstr_intern(s.entry->data + start, n);
}
String string_substring(String s, int64_t start) {
    if (s.entry == NULL || start < 0) return string_lit("");
    if ((size_t)start >= s.entry->length) return string_lit("");
    return string_substring_len(s, start, (int64_t)(s.entry->length - (size_t)start));
}

static String dstr_map_chars(String s, int upper) {
    if (s.entry == NULL || s.entry->length == 0) return string_lit("");
    char* buf = (char*)d2c_xalloc(s.entry->length + 1);
    for (size_t i = 0; i < s.entry->length; i++) {
        char c = s.entry->data[i];
        if (upper && c >= 'a' && c <= 'z') c = (char)(c - 32);
        if (!upper && c >= 'A' && c <= 'Z') c = (char)(c + 32);
        buf[i] = c;
    }
    buf[s.entry->length] = 0;
    String out = dstr_intern(buf, s.entry->length);
    d2c_free(buf);
    return out;
}
String string_to_upper_case_impl(String s) { return dstr_map_chars(s, 1); }

String string_replace_first_impl(String s, String from, String to, int64_t start) {
    if (s.entry == NULL || from.entry == NULL || from.entry->length == 0) return s;
    if (start < 0) start = 0;
    size_t n = s.entry->length;
    size_t fl = from.entry->length;
    size_t tl = to.entry != NULL ? to.entry->length : 0;
    if ((size_t)start > n || fl > n) return s;
    for (size_t i = (size_t)start; i + fl <= n; i++) {
        if (memcmp(s.entry->data + i, from.entry->data, fl) != 0) continue;
        size_t outn = n - fl + tl;
        char* buf = (char*)d2c_xalloc(outn + 1);
        if (buf == NULL) return s;
        memcpy(buf, s.entry->data, i);
        if (tl > 0) memcpy(buf + i, to.entry->data, tl);
        memcpy(buf + i + tl, s.entry->data + i + fl, n - (i + fl));
        buf[outn] = '\0';
        String out = dstr_intern(buf, outn);
        d2c_free(buf);
        return out;
    }
    return s;
}

String string_replace_range_impl(String s, int64_t start, int64_t end, String repl) {
    if (s.entry == NULL) return s;
    size_t n = s.entry->length;
    if (start < 0) start = 0;
    if (end < start) end = start;
    if ((size_t)start > n) start = (int64_t)n;
    if ((size_t)end > n) end = (int64_t)n;
    size_t rl = repl.entry != NULL ? repl.entry->length : 0;
    size_t outn = (size_t)start + rl + (n - (size_t)end);
    char* buf = (char*)d2c_xalloc(outn + 1);
    if (buf == NULL) return s;
    memcpy(buf, s.entry->data, (size_t)start);
    if (rl > 0) memcpy(buf + start, repl.entry->data, rl);
    memcpy(buf + (size_t)start + rl, s.entry->data + end, n - (size_t)end);
    buf[outn] = '\0';
    String out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}

String string_pad_impl(String s, int64_t width, String pad, int left) {
    size_t n = s.entry != NULL ? s.entry->length : 0;
    if (width <= (int64_t)n) return s;
    size_t pl = (pad.entry != NULL && pad.entry->length > 0) ? pad.entry->length : 1;
    const char* ps = (pad.entry != NULL && pad.entry->length > 0) ? pad.entry->data : " ";
    size_t need = (size_t)width - n;
    size_t outn = n + need;
    char* buf = (char*)d2c_xalloc(outn + 1);
    if (buf == NULL) return s;
    if (left) {
        size_t at = 0;
        while (at < need) {
            size_t c = pl;
            if (at + c > need) c = need - at;
            memcpy(buf + at, ps, c);
            at += c;
        }
        if (n > 0) memcpy(buf + need, s.entry->data, n);
    } else {
        if (n > 0) memcpy(buf, s.entry->data, n);
        size_t at = n;
        while (at < outn) {
            size_t c = pl;
            if (at + c > outn) c = outn - at;
            memcpy(buf + at, ps, c);
            at += c;
        }
    }
    buf[outn] = '\0';
    String out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}

static String dstr_trim_side(String s, int left) {
    if (s.entry == NULL) return s;
    size_t b = 0;
    size_t e = s.entry->length;
    if (left) {
        while (b < e && (s.entry->data[b] == ' ' || s.entry->data[b] == '\n' ||
                         s.entry->data[b] == '\t' || s.entry->data[b] == '\r')) b++;
    } else {
        while (e > b && (s.entry->data[e - 1] == ' ' || s.entry->data[e - 1] == '\n' ||
                         s.entry->data[e - 1] == '\t' || s.entry->data[e - 1] == '\r')) e--;
    }
    return dstr_intern(s.entry->data + b, e - b);
}

String string_trim_left_impl(String s) { return dstr_trim_side(s, 1); }
String string_trim_right_impl(String s) { return dstr_trim_side(s, 0); }

int64_t string_last_index_of_impl(String s, String pat, int64_t from) {
    if (s.entry == NULL || pat.entry == NULL || pat.entry->length == 0) return -1;
    size_t n = s.entry->length;
    size_t pl = pat.entry->length;
    if (pl > n) return -1;
    size_t lim = n - pl;
    if (from >= 0 && (size_t)from < lim) lim = (size_t)from;
    size_t i = lim;
    for (;;) {
        if (memcmp(s.entry->data + i, pat.entry->data, pl) == 0) return (int64_t)i;
        if (i == 0) break;
        i--;
    }
    return -1;
}

int64_t string_code_unit_at_impl(String s, int64_t index) {
    if (s.entry == NULL || index < 0 || (size_t)index >= s.entry->length) return 0;
    return (unsigned char)s.entry->data[index];
}

String string_to_lower_case_impl(String s) { return dstr_map_chars(s, 0); }

RegExp* dregexp_new(String pattern, bool multiLine, bool caseSensitive, bool unicode, bool dotAll) {
    RegExp* re = (RegExp*)gc_alloc(sizeof(RegExp), NULL);
    re->pattern = pattern;
    re->multiLine = multiLine;
    re->caseSensitive = caseSensitive;
    re->unicode = unicode;
    re->dotAll = dotAll;
    return re;
}

String string_replace_all_pattern(String s, String from, String to) {
    if (from.entry == NULL || from.entry->length == 0) return s;
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t fn = from.entry->length;
    size_t tn = to.entry == NULL ? 0 : to.entry->length;
    size_t cap = hn + 1;
    char* buf = (char*)d2c_xalloc(cap);
    size_t n = 0;
    size_t i = 0;
    while (i < hn) {
        if (i + fn <= hn && memcmp(h + i, from.entry->data, fn) == 0) {
            if (n + tn + 1 > cap) {
                cap = (n + tn + 1) * 2;
                buf = (char*)d2c_xrealloc(buf, cap);
            }
            if (tn > 0) memcpy(buf + n, string_chars(to), tn);
            n += tn;
            i += fn;
        } else {
            if (n + 2 > cap) {
                cap *= 2;
                buf = (char*)d2c_xrealloc(buf, cap);
            }
            buf[n++] = h[i++];
        }
    }
    String out = dstr_intern(buf, n);
    d2c_free(buf);
    return out;
}

typedef struct Rx {
    const char* p;
    size_t pn;
    const char* s;
    size_t sn;
    int cs;
    int dotAll;
} Rx;

static int rx_fold(int cs, unsigned char c) {
    if (!cs && c >= 'A' && c <= 'Z') return c - 'A' + 'a';
    return c;
}
static int rx_eq(int cs, unsigned char a, unsigned char b) {
    return rx_fold(cs, a) == rx_fold(cs, b);
}
static int rx_ws(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v';
}
static int rx_wd(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}
static size_t rx_class_end(const char* p, size_t i, size_t n) {
    if (i < n && p[i] == '^') i++;
    while (i < n && p[i] != ']') {
        if (p[i] == '\\' && i + 1 < n) i += 2;
        else i++;
    }
    if (i < n && p[i] == ']') i++;
    return i;
}
static int rx_class_match(Rx* r, size_t a, size_t b, unsigned char ch) {
    int neg = 0;
    size_t i = a;
    int ok = 0;
    if (i < b && r->p[i] == '^') { neg = 1; i++; }
    while (i < b && r->p[i] != ']') {
        if (r->p[i] == '\\' && i + 1 < b) {
            char e = r->p[i + 1];
            if (e == 's') ok = ok || rx_ws(ch);
            else if (e == 'S') ok = ok || !rx_ws(ch);
            else if (e == 'd') ok = ok || (ch >= '0' && ch <= '9');
            else if (e == 'w') ok = ok || rx_wd(ch);
            else ok = ok || rx_eq(r->cs, ch, (unsigned char)e);
            i += 2;
            continue;
        }
        if (i + 2 < b && r->p[i + 1] == '-' && r->p[i + 2] != ']') {
            unsigned char lo = (unsigned char)rx_fold(r->cs, (unsigned char)r->p[i]);
            unsigned char hi = (unsigned char)rx_fold(r->cs, (unsigned char)r->p[i + 2]);
            unsigned char c2 = (unsigned char)rx_fold(r->cs, ch);
            if (c2 >= lo && c2 <= hi) ok = 1;
            i += 3;
            continue;
        }
        if (rx_eq(r->cs, ch, (unsigned char)r->p[i])) ok = 1;
        i++;
    }
    return neg ? !ok : ok;
}
static size_t rx_atom_span(Rx* r, size_t pi, size_t pn) {
    if (pi >= pn) return pi;
    if (r->p[pi] == '(') {
        int depth = 1;
        size_t i = pi + 1;
        for (; i < pn && depth > 0; i++) {
            if (r->p[i] == '\\') { i++; continue; }
            if (r->p[i] == '[') { i = rx_class_end(r->p, i + 1, pn) - 1; continue; }
            if (r->p[i] == '(') depth++;
            else if (r->p[i] == ')') depth--;
        }
        return i;
    }
    if (r->p[pi] == '[') return rx_class_end(r->p, pi + 1, pn);
    if (r->p[pi] == '\\' && pi + 1 < pn) return pi + 2;
    return pi + 1;
}
static size_t rx_top_bar(Rx* r, size_t pi, size_t pn) {
    int depth = 0;
    for (size_t i = pi; i < pn; i++) {
        if (r->p[i] == '\\') { i++; continue; }
        if (r->p[i] == '[') { i = rx_class_end(r->p, i + 1, pn) - 1; continue; }
        if (r->p[i] == '(') depth++;
        else if (r->p[i] == ')' && depth > 0) depth--;
        else if (r->p[i] == '|' && depth == 0) return i;
    }
    return (size_t)-1;
}
static int rx_rec(Rx* r, size_t pi, size_t pn, size_t si, size_t* end);
static int rx_one(Rx* r, size_t pi, size_t pn, size_t si, size_t* next_si) {
    if (pi >= pn || si > r->sn) return 0;
    char c = r->p[pi];
    if (c == '(') {
        size_t span = rx_atom_span(r, pi, pn);
        if (span == pi || r->p[span - 1] != ')') return 0;
        return rx_rec(r, pi + 1, span - 1, si, next_si);
    }
    if (c == '[') {
        size_t endc = rx_class_end(r->p, pi + 1, pn);
        if (si >= r->sn) return 0;
        if (!rx_class_match(r, pi + 1, endc, (unsigned char)r->s[si])) return 0;
        *next_si = si + 1;
        return 1;
    }
    if (c == '\\' && pi + 1 < pn) {
        if (si >= r->sn) return 0;
        unsigned char ch = (unsigned char)r->s[si];
        char e = r->p[pi + 1];
        int ok = 0;
        if (e == 's') ok = rx_ws(ch);
        else if (e == 'S') ok = !rx_ws(ch);
        else if (e == 'd') ok = ch >= '0' && ch <= '9';
        else if (e == 'w') ok = rx_wd(ch);
        else ok = rx_eq(r->cs, ch, (unsigned char)e);
        if (!ok) return 0;
        *next_si = si + 1;
        return 1;
    }
    if (c == '.') {
        if (si >= r->sn) return 0;
        if (!r->dotAll && r->s[si] == '\n') return 0;
        *next_si = si + 1;
        return 1;
    }
    if (si >= r->sn) return 0;
    if (!rx_eq(r->cs, (unsigned char)r->s[si], (unsigned char)c)) return 0;
    *next_si = si + 1;
    return 1;
}
static int rx_rec(Rx* r, size_t pi, size_t pn, size_t si, size_t* end) {
    size_t bar = rx_top_bar(r, pi, pn);
    if (bar != (size_t)-1) {
        if (rx_rec(r, pi, bar, si, end)) return 1;
        return rx_rec(r, bar + 1, pn, si, end);
    }
    if (pi >= pn) { *end = si; return 1; }
    size_t atom = rx_atom_span(r, pi, pn);
    size_t after = atom;
    char q = 0;
    if (after < pn && (r->p[after] == '*' || r->p[after] == '+' || r->p[after] == '?')) {
        q = r->p[after];
        after++;
    }
    if (q == 0) {
        size_t nsi = si;
        if (!rx_one(r, pi, pn, si, &nsi)) return 0;
        return rx_rec(r, after, pn, nsi, end);
    }
    if (q == '?') {
        size_t nsi = si;
        if (rx_one(r, pi, pn, si, &nsi) && nsi != si && rx_rec(r, after, pn, nsi, end)) return 1;
        return rx_rec(r, after, pn, si, end);
    }
    size_t pos[256];
    int npos = 0;
    pos[npos++] = si;
    size_t cur = si;
    while (npos < 256) {
        size_t nsi = cur;
        if (!rx_one(r, pi, pn, cur, &nsi) || nsi == cur) break;
        cur = nsi;
        pos[npos++] = cur;
    }
    int min = q == '+' ? 1 : 0;
    if (npos - 1 < min) return 0;
    for (int k = npos - 1; k >= min; k--) {
        if (rx_rec(r, after, pn, pos[k], end)) return 1;
    }
    return 0;
}
static int rx_at(RegExp* re, const char* s, size_t sn, size_t i, size_t* end) {
    if (re == NULL || re->pattern.entry == NULL) return 0;
    Rx r;
    r.p = re->pattern.entry->data;
    r.pn = re->pattern.entry->length;
    r.s = s;
    r.sn = sn;
    r.cs = re->caseSensitive;
    r.dotAll = re->dotAll;
    return rx_rec(&r, 0, r.pn, i, end);
}

String string_replace_all_regexp(String s, RegExp* re, String to) {
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t tn = to.entry == NULL ? 0 : to.entry->length;
    size_t cap = hn + 16;
    char* buf = (char*)d2c_xalloc(cap);
    size_t n = 0;
    size_t i = 0;
    if (buf == NULL) return s;
    while (i < hn) {
        size_t end = i;
        if (rx_at(re, h, hn, i, &end) && end > i) {
            if (n + tn + 1 > cap) {
                cap = (n + tn + 16) * 2;
                buf = (char*)d2c_xrealloc(buf, cap);
            }
            if (tn > 0) memcpy(buf + n, string_chars(to), tn);
            n += tn;
            i = end;
        } else {
            if (n + 2 > cap) {
                cap *= 2;
                buf = (char*)d2c_xrealloc(buf, cap);
            }
            buf[n++] = h[i++];
        }
    }
    String out = dstr_intern(buf, n);
    d2c_free(buf);
    return out;
}

List* string_split_regexp(String s, RegExp* re) {
    List* out = list_new();
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t i = 0;
    size_t start = 0;
    while (i < hn) {
        size_t end = i;
        if (rx_at(re, h, hn, i, &end) && end > i) {
            darray_push(out->data, dval_str_impl(dstr_intern(h + start, i - start)));
            i = end;
            start = i;
        } else {
            i++;
        }
    }
    darray_push(out->data, dval_str_impl(dstr_intern(h + start, hn - start)));
    return out;
}

List* string_split_pattern(String s, String sep) {
    List* out = list_new();
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t sn = sep.entry == NULL ? 0 : sep.entry->length;
    if (sn == 0) {
        for (size_t i = 0; i < hn; i++) darray_push(out->data, dval_str_impl(string_from_char((unsigned char)h[i])));
        return out;
    }
    size_t i = 0;
    while (i <= hn) {
        const char* at = strstr(h + i, string_chars(sep));
        size_t end = at == NULL ? hn : (size_t)(at - h);
        darray_push(out->data, dval_str_impl(dstr_intern(h + i, end - i)));
        if (at == NULL) break;
        i = end + sn;
    }
    return out;
}

void string_buffer_write(StringBuffer* b, String s) {
    if (b == NULL) return;
    size_t n = s.entry == NULL ? 0 : s.entry->length;
    size_t old = b->length < 0 ? 0 : (size_t)b->length;
    char* next = (char*)d2c_xrealloc(b->data, old + n + 1);
    if (next == NULL) return;
    if (n > 0) memcpy(next + old, s.entry->data, n);
    next[old + n] = 0;
    b->data = next;
    b->length = (int)(old + n);
}

bool promise_is_completed(Promise* p) { return p != NULL && p->done; }
bool promise_is_pending(Promise* p) { return p != NULL && !p->done && !p->failed; }
bool promise_is_error(Promise* p) { return p != NULL && p->failed; }
DVal promise_typed_result(Promise* p) { return p == NULL ? dval_null() : p->value; }
static GlobalScheduler g_scheduler;

typedef struct D2C_Delay {
    int64_t due;
    AnyGC* fn;
    Promise* complete;
} D2C_Delay;

#define D2C_Q 64
static D2C_Delay g_delay[D2C_Q];
static int g_delay_n;
static AnyGC* g_active[D2C_Q];
static int g_active_n;

static AnyGC* d2c_call0(AnyGC* fn) {
    if (fn == NULL) return NULL;
    D2CFnPtr fp = ((DFn*)fn)->fnPtr;
    if (fp == NULL) return NULL;
    return ((AnyGC* (*)(AnyGC*))fp)(fn);
}

static void d2c_queue_delay(int64_t delayTicks, AnyGC* fn, Promise* complete) {
    if (g_delay_n >= D2C_Q) {
        dart_throw_kind(DART_EX_STATE, string_lit("delayed task queue full"));
        return;
    }
    int64_t now = g_scheduler._currentTick;
    g_delay[g_delay_n].due = now + (delayTicks < 0 ? 0 : delayTicks);
    g_delay[g_delay_n].fn = fn;
    g_delay[g_delay_n].complete = complete;
    g_delay_n++;
}

Promise* promise_delayed(int64_t ticks, AnyGC* computation) {
    Promise* p = promise_new();
    d2c_queue_delay(ticks, computation, p);
    d2c_arm_exit();
    return p;
}
void promise_add_keep_alive(Promise* p, AnyGC* keep) {
    (void)p;
    (void)keep;
}
/* 已失败的 source 立刻跑回调。还在挂起的 source 等它结束再跑，
 * 否则 async 推迟执行后 catchError 会看到一个尚未失败的 Promise。 */
Promise* promise_catch_error(Promise* source, void* callback) {
    if (source == NULL || callback == NULL) return source;
    if (!source->done && !source->failed) {
        Promise* next = promise_new();
        d2c_listen_catch(source, (AnyGC*)callback, next);
        return next;
    }
    if (!source->failed) return source;
    DFn* fn = (DFn*)callback;
    if (fn->fnPtr == NULL) return source;
    AnyGC* error = source->errorObj;
    D2C_PIN(error);
    Promise* next = promise_new();
    D2C_PIN(next);
    DExFrame fr;
    fr.prev = g_ex_frame;
    fr.pins = d2c_pin_depth();
    g_ex_frame = &fr;
    if (setjmp(fr.buf) == 0) {
        AnyGC* result = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)((AnyGC*)fn, error);
        g_ex_frame = fr.prev;
        promise_complete(next, result);
    } else {
        g_ex_frame = fr.prev;
        promise_fail(next, NULL);
    }
    return next;
}

static void tuple_box_gc_mark(AnyGC* obj, int flag) {
    TupleBox* t = (TupleBox*)obj;
    for (int i = 0; i < t->count; i++) d2c_mark_dval(t->items[i], flag);
}

/* "(1, 2, name: x)"：命名字段名取自逗号分隔的 names。 */
static String tuple_box_to_string(AnyGC* obj) {
    TupleBox* t = (TupleBox*)obj;
    String* parts = (String*)d2c_xalloc(sizeof(String) * (size_t)(4 * t->count + 2));
    const char* name = t->names;
    char buf[64];
    int k = 0;
    parts[k++] = string_lit("(");
    for (int i = 0; i < t->count; i++) {
        if (i) parts[k++] = string_lit(", ");
        if (i >= t->npos && name != NULL && *name) {
            const char* end = strchr(name, ',');
            size_t len = end ? (size_t)(end - name) : strlen(name);
            if (len > sizeof buf - 1) len = sizeof buf - 1;
            memcpy(buf, name, len);
            buf[len] = '\0';
            parts[k++] = string_intern_c_str(buf);
            parts[k++] = string_lit(": ");
            name = end ? end + 1 : name + len;
        }
        parts[k++] = dval_as_str(t->items[i]);
    }
    parts[k++] = string_lit(")");
    String out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}

static const ClassInfo TupleBox_info = {
    .typeName = "Record", .destroy = gc_destroy_free, .gcMark = tuple_box_gc_mark,
    .toString = tuple_box_to_string,
};

static bool d2c_is_record(const AnyGC* p) { return p != NULL && p->classInfo == &TupleBox_info; }

AnyGC* d2c_record_new(int count, int npos, const char* names, const DVal* items) {
    TupleBox* t = (TupleBox*)gc_alloc(sizeof(TupleBox) + sizeof(DVal) * (size_t)count, &TupleBox_info);
    t->count = count;
    t->npos = npos;
    t->names = names;
    t->items = (DVal*)(t + 1);
    for (int i = 0; i < count; i++) t->items[i] = items[i];
    return (AnyGC*)t;
}

DVal d2c_record_at(const void* record, int index) {
    const TupleBox* t = (const TupleBox*)record;
    if (t == NULL || index < 0 || index >= t->count) return dval_null();
    return t->items[index];
}

bool d2c_record_eq(const void* a, const void* b) {
    const TupleBox* x = (const TupleBox*)a;
    const TupleBox* y = (const TupleBox*)b;
    if (x == y) return true;
    if (x == NULL || y == NULL || x->count != y->count || x->npos != y->npos) return false;
    if ((x->names == NULL) != (y->names == NULL) || (x->names && strcmp(x->names, y->names) != 0)) return false;
    for (int i = 0; i < x->count; i++) if (!dval_eq(x->items[i], y->items[i])) return false;
    return true;
}

void std_vector_resize(std_vector* v, int n) {
    if (v == NULL) return;
    if (n < 0) n = 0;
    v->data = d2c_xrealloc(v->data, (size_t)n * sizeof(int64_t));
    if (n > v->count) memset((int64_t*)v->data + v->count, 0, (size_t)(n - v->count) * sizeof(int64_t));
    v->count = n;
}
void std_vector_assign(std_vector* v, const void* begin, const void* end) {
    if (v == NULL) return;
    if (begin == NULL || end == NULL || (const char*)end <= (const char*)begin) {
        v->count = 0;
        return;
    }
    size_t bytes = (size_t)((const char*)end - (const char*)begin);
    v->data = d2c_xrealloc(v->data, bytes);
    memcpy(v->data, begin, bytes);
    v->count = (int)(bytes / sizeof(int64_t));
    if (v->count == 0 && bytes > 0) v->count = (int)bytes;
}
int std_vector_size(const std_vector* v) { return v == NULL ? 0 : v->count; }
bool std_vector_empty(const std_vector* v) { return std_vector_size(v) == 0; }
void* std_vector_data(std_vector* v) { return v == NULL ? NULL : v->data; }

bool dart_is_obj(const void* p) { return p != NULL; }
bool dart_is_dval(DVal v) {
    if (v.kind == 5) return v.as.obj != NULL;
    return v.kind != 0;
}

AnyGC* d2c_dyn_index(AnyGC* obj, AnyGC* key) {
    if (obj == NULL) return NULL;
    Map* map = (Map*)obj;
    if (map->keys == NULL) return NULL;
    int i = dmap_find(map, unbox_val(key));
    if (i < 0) return NULL;
    return box_val(map->values->items[i]);
}

void d2c_dyn_set_index(AnyGC* obj, AnyGC* key, AnyGC* value) {
    if (obj == NULL || ((Map*)obj)->keys == NULL) return;
    Map* map = (Map*)obj;
    DVal k = unbox_val(key);
    DVal v = unbox_val(value);
    int i = dmap_find(map, k);
    if (i < 0) {
        darray_push(map->keys, k);
        darray_push(map->values, v);
        dmap_index_new(map, map->keys->length - 1);
    } else {
        map->values->items[i] = v;
    }
}

const ClassInfo StringBox_classInfo = { .typeName = "StringBox", .destroy = gc_destroy_free };

int64_t duration_ms(Duration* d) { return d == NULL ? 0 : d->micros / 1000; }

int64_t d2c_compare_to(const void* info, AnyGC* self, AnyGC* other) {
    (void)info;
    if (self == NULL && other == NULL) return 0;
    if (self == NULL) return -1;
    if (other == NULL) return 1;
    return d2c_compare_dval(unbox_val(self), unbox_val(other));
}

int64_t d2c_compare_dval(DVal a, DVal b) {
    int an = a.kind == 1 || a.kind == 2;
    int bn = b.kind == 1 || b.kind == 2;
    if (an && bn) {
        double x = a.kind == 1 ? (double)a.as.i64 : a.as.f64;
        double y = b.kind == 1 ? (double)b.as.i64 : b.as.f64;
        return (x > y) - (x < y);
    }
    if (a.kind != b.kind) return (a.kind > b.kind) - (a.kind < b.kind);
    if (a.kind == 3) return (a.as.b > b.as.b) - (a.as.b < b.as.b);
    if (a.kind == 4) {
        size_t na = a.as.str.entry == NULL ? 0 : a.as.str.entry->length;
        size_t nb = b.as.str.entry == NULL ? 0 : b.as.str.entry->length;
        size_t n = na < nb ? na : nb;
        int c = n == 0 ? 0 : memcmp(string_chars(a.as.str), string_chars(b.as.str), n);
        if (c < 0) return -1;
        if (c > 0) return 1;
        return (na > nb) - (na < nb);
    }
    if (a.kind == 5) {
        if (a.as.obj == b.as.obj) return 0;
        return (a.as.obj > b.as.obj) - (a.as.obj < b.as.obj);
    }
    return 0;
}

String string_trim(String s) {
    if (s.entry == NULL) return s;
    size_t b = 0;
    size_t e = s.entry->length;
    while (b < e && (s.entry->data[b] == ' ' || s.entry->data[b] == '\n' || s.entry->data[b] == '\t')) b++;
    while (e > b && (s.entry->data[e - 1] == ' ' || s.entry->data[e - 1] == '\n' || s.entry->data[e - 1] == '\t')) e--;
    return dstr_intern(s.entry->data + b, e - b);
}

const char* string_c_str(String s) { return string_chars(s); }

StringBox* string_box_init(StringBox* self, String v) {
    if (self == NULL) return NULL;
    self->value = v;
    self->base.classInfo = &StringBox_classInfo;
    return self;
}

static void string_buffer_mark(AnyGC* obj, int flag) {
    (void)obj;
    (void)flag;
}

static void string_buffer_destroy(AnyGC* obj) {
    StringBuffer* b = (StringBuffer*)obj;
    d2c_free(b->data);
    b->data = NULL;
    b->length = 0;
}

static String string_buffer_to_string(AnyGC* obj) {
    StringBuffer* b = (StringBuffer*)obj;
    return b->data == NULL ? string_lit("") : dstr_intern(b->data, (size_t)b->length);
}

const ClassInfo StringBuffer_classInfo = {
    .typeName = "StringBuffer",
    .destroy = string_buffer_destroy,
    .gcMark = string_buffer_mark,
    .toString = string_buffer_to_string,
};

StringBuffer* string_buffer_init(StringBuffer* self) {
    if (self == NULL) return NULL;
    self->base.classInfo = &StringBuffer_classInfo;
    self->data = NULL;
    self->length = 0;
    return self;
}

String d2c_runtime_type(AnyGC* p) {
    if (p == NULL || p->classInfo == NULL || p->classInfo->typeName == NULL) {
        return string_lit("Object");
    }
    return string_lit(p->classInfo->typeName);
}

String d2c_obj_to_string(void* p) {
    AnyGC* o = (AnyGC*)p;
    if (o != NULL && o->classInfo != NULL && o->classInfo->toString != NULL) {
        return o->classInfo->toString(o);
    }
    return string_lit("");
}

__attribute__((weak))
GlobalScheduler* global_scheduler_instance(void) { return &g_scheduler; }

__attribute__((weak))
GlobalScheduler* global_scheduler_new__(GlobalScheduler* this_) {
    if (this_ == NULL) this_ = &g_scheduler;
    this_->_currentTick = 0;
    return this_;
}

typedef struct D2C_SM {
    AnyGC base;
    int64_t smState;
    Promise* promise;
} D2C_SM;

typedef struct D2C_StepInfo {
    ClassInfo base;
    bool (*step)(AnyGC*);
} D2C_StepInfo;

__attribute__((weak))
void global_scheduler_tick(GlobalScheduler* this_) {
    if (this_ == NULL) this_ = &g_scheduler;
    this_->_currentTick++;
    int64_t now = this_->_currentTick;
    int i = 0;
    while (i < g_delay_n) {
        if (g_delay[i].due > now) { i++; continue; }
        D2C_Delay task = g_delay[i];
        g_delay[i] = g_delay[--g_delay_n];
        AnyGC* result = d2c_call0(task.fn);
        if (task.complete) promise_complete(task.complete, result);
    }
    i = 0;
    while (i < g_active_n) {
        AnyGC* sm = g_active[i];
        D2C_SM* body = (D2C_SM*)sm;
        Promise* p = body->promise;
        if (p != NULL && (p->done || p->failed)) {
            g_active[i] = g_active[--g_active_n];
            continue;
        }
        D2C_StepInfo* ci = (D2C_StepInfo*)sm->classInfo;
        bool finished = ci == NULL || ci->step == NULL || ci->step(sm);
        p = body->promise;
        if (finished || (p != NULL && (p->done || p->failed))) {
            g_active[i] = g_active[--g_active_n];
        } else {
            i++;
        }
    }
}

__attribute__((weak))
void global_scheduler_reset(GlobalScheduler* this_) {
    if (this_ == NULL) this_ = &g_scheduler;
    this_->_currentTick = 0;
    g_delay_n = 0;
    g_active_n = 0;
}

__attribute__((weak))
void global_scheduler_register_active_promise(GlobalScheduler* this_, Promise* promise) {
    (void)this_;
    if (promise == NULL || g_active_n >= D2C_Q) return;
    /* 直接登记的 Promise 没有 step。挂一个空机器会误步进。
       状态机走 AsyncStateMachine_start。这里只保证队列里有事可做，
       让 sm_await 不会在 Promise 尚未完成时立刻放弃。 */
    (void)promise;
}

__attribute__((weak))
void global_scheduler_register_delayed_task(GlobalScheduler* this_, int64_t delayTicks, DFn* callback) {
    (void)this_;
    d2c_queue_delay(delayTicks, (AnyGC*)callback, NULL);
}

__attribute__((weak))
bool global_scheduler_get_has_active_tasks(GlobalScheduler* this_) {
    (void)this_;
    return g_active_n > 0 || g_delay_n > 0;
}

#if defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define D2C_ASAN 1
#  endif
#endif
#if defined(__SANITIZE_ADDRESS__)
#  define D2C_ASAN 1
#endif
#ifdef D2C_ASAN
#define D2C_NO_ASAN __attribute__((no_sanitize("address")))
void __sanitizer_start_switch_fiber(void** fake_stack_save, const void* bottom, size_t size);
void __sanitizer_finish_switch_fiber(void* fake_stack_save, const void** bottom_old, size_t* size_old);
void __asan_unpoison_memory_region(void const volatile* addr, size_t size);
#else
#define D2C_NO_ASAN
#endif

#define D2C_FIBER_STACK (64 * 1024)

typedef struct D2CFiber D2CFiber;
struct D2CFiber {
    jmp_buf caller;
    jmp_buf resume;
    void* stack;
    size_t stack_size;
    D2CAsyncThunk fn;
    void* arg;
    size_t arg_bytes;
    Promise* promise;
    int started;
    int done;
    int queued;
    int pin_base;
    int saved_n;
    int saved_cap;
    AnyGC*** saved_pins;
    AnyGC** saved_vals;
    DExFrame* ex_base;
    DExFrame* ex_frame;
    const void* caller_bottom;
    size_t caller_size;
    void* asan_fake;
    D2CFiber* live_next;
};

typedef struct D2CTask {
    void (*fn)(void*);
    void* arg;
    size_t arg_bytes;
    int free_arg;
} D2CTask;

typedef struct D2CListen {
    Promise* p;
    AnyGC* cb;
    Promise* next;
    D2CFiber* fiber;
} D2CListen;

typedef struct D2CTypes {
    AnyGC* obj;
    const char* name[8];
    int n;
} D2CTypes;

static D2CTask* g_tasks;
static int g_task_cap, g_task_head, g_task_n;
static void* g_scan_p;
static size_t g_scan_n;
static D2CFiber* g_fiber;
static D2CFiber* g_live_fibers;
static D2CListen* g_listen;
static int g_listen_n, g_listen_cap;
static D2CTypes* g_types;
static int g_types_n, g_types_cap;
static int g_exit_armed;
static int g_draining;

static void d2c_fiber_enter(D2CFiber* f);
static void d2c_fiber_enter_task(void* vp);
static void d2c_pump(Promise* until);

static void d2c_task_push(D2CTask t) {
    if (g_task_n == g_task_cap) {
        int ncap = g_task_cap == 0 ? 64 : g_task_cap * 2;
        D2CTask* neu = (D2CTask*)d2c_xalloc(sizeof(D2CTask) * (size_t)ncap);
        for (int i = 0; i < g_task_n; i++) neu[i] = g_tasks[(g_task_head + i) % g_task_cap];
        d2c_free(g_tasks);
        g_tasks = neu;
        g_task_cap = ncap;
        g_task_head = 0;
    }
    g_tasks[(g_task_head + g_task_n) % g_task_cap] = t;
    g_task_n++;
}

static void d2c_on_exit(void) {
    if (g_draining) return;
    g_draining = 1;
    d2c_pump(NULL);
    g_draining = 0;
}

static void d2c_arm_exit(void) {
    if (g_exit_armed) return;
    g_exit_armed = 1;
    atexit(d2c_on_exit);
}

void d2c_enqueue_micro(void (*fn)(void*), void* arg, size_t arg_bytes) {
    D2CTask t;
    t.fn = fn;
    t.arg = arg;
    t.arg_bytes = arg_bytes;
    t.free_arg = arg_bytes > 0;
    d2c_task_push(t);
    d2c_arm_exit();
}

static int d2c_run_one_micro(void) {
    if (g_task_n == 0) return 0;
    D2CTask t = g_tasks[g_task_head];
    g_task_head = (g_task_head + 1) % g_task_cap;
    g_task_n--;
    g_scan_p = t.arg;
    g_scan_n = t.arg_bytes;
    t.fn(t.arg);
    g_scan_p = NULL;
    g_scan_n = 0;
    if (t.free_arg) d2c_free(t.arg);
    return 1;
}

static int d2c_fire_one_timer(void) {
    if (g_delay_n == 0) return 0;
    int best = 0;
    for (int i = 1; i < g_delay_n; i++) {
        if (g_delay[i].due < g_delay[best].due) best = i;
    }
    D2C_Delay task = g_delay[best];
    memmove(&g_delay[best], &g_delay[best + 1], (size_t)(g_delay_n - best - 1) * sizeof(D2C_Delay));
    g_delay_n--;
    if (g_scheduler._currentTick < task.due) g_scheduler._currentTick = task.due;
    AnyGC* result = d2c_call0(task.fn);
    if (task.complete) promise_complete(task.complete, result);
    return 1;
}

static void d2c_pump(Promise* until) {
    for (int steps = 0; steps < 1000000; steps++) {
        if (until != NULL && (until->done || until->failed)) return;
        if (d2c_run_one_micro()) continue;
        if (until != NULL && (until->done || until->failed)) return;
        if (d2c_fire_one_timer()) continue;
        return;
    }
}

static void d2c_listen_add(D2CListen w) {
    if (g_listen_n == g_listen_cap) {
        g_listen_cap = g_listen_cap == 0 ? 16 : g_listen_cap * 2;
        g_listen = (D2CListen*)d2c_xrealloc(g_listen, sizeof(D2CListen) * (size_t)g_listen_cap);
    }
    g_listen[g_listen_n++] = w;
}

static void d2c_wake_fiber(D2CFiber* f) {
    if (f == NULL || f->done || f->queued) return;
    f->queued = 1;
    D2CTask t;
    t.fn = d2c_fiber_enter_task;
    t.arg = f;
    t.arg_bytes = 0;
    t.free_arg = 0;
    d2c_task_push(t);
}

static void d2c_run_catch(Promise* source, AnyGC* callback, Promise* next) {
    if (source == NULL || next == NULL) return;
    if (!source->failed) {
        promise_complete(next, box_val(source->value));
        return;
    }
    DFn* fn = (DFn*)callback;
    if (fn == NULL || fn->fnPtr == NULL) {
        promise_fail(next, source->errorObj);
        return;
    }
    AnyGC* error = source->errorObj;
    D2C_PIN(error);
    D2C_PIN(next);
    DExFrame fr;
    fr.prev = g_ex_frame;
    fr.pins = d2c_pin_depth();
    g_ex_frame = &fr;
    if (setjmp(fr.buf) == 0) {
        AnyGC* result = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)((AnyGC*)fn, error);
        g_ex_frame = fr.prev;
        promise_complete(next, result);
    } else {
        g_ex_frame = fr.prev;
        promise_fail(next, NULL);
    }
}

static void d2c_run_then(void* vp) {
    D2CListen* w = (D2CListen*)vp;
    if (w->next != NULL) {
        d2c_run_catch(w->p, w->cb, w->next);
        return;
    }
    if (w->p == NULL || w->p->failed || w->cb == NULL) return;
    DFn* fn = (DFn*)w->cb;
    if (fn->fnPtr == NULL) return;
    ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)((AnyGC*)fn, box_val(w->p->value));
}

static void d2c_promise_ready(Promise* p) {
    int kept = 0;
    for (int i = 0; i < g_listen_n; i++) {
        D2CListen w = g_listen[i];
        if (w.p != p) {
            g_listen[kept++] = w;
            continue;
        }
        if (w.fiber != NULL) d2c_wake_fiber(w.fiber);
        if (w.cb != NULL || w.next != NULL) {
            D2CListen* copy = (D2CListen*)d2c_xalloc(sizeof(D2CListen));
            *copy = w;
            copy->fiber = NULL;
            d2c_enqueue_micro(d2c_run_then, copy, sizeof(D2CListen));
        }
    }
    g_listen_n = kept;
}

static void d2c_listen_fiber(Promise* p, D2CFiber* f) {
    D2CListen w;
    memset(&w, 0, sizeof w);
    w.p = p;
    w.fiber = f;
    d2c_listen_add(w);
}

static void d2c_listen_catch(Promise* src, AnyGC* cb, Promise* next) {
    D2CListen w;
    memset(&w, 0, sizeof w);
    w.p = src;
    w.cb = cb;
    w.next = next;
    d2c_listen_add(w);
    d2c_arm_exit();
}

void d2c_listen_value(Promise* p, AnyGC* cb) {
    if (p == NULL || cb == NULL) return;
    if (p->done && !p->failed) {
        DFn* fn = (DFn*)cb;
        if (fn->fnPtr != NULL) ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)((AnyGC*)fn, box_val(p->value));
        return;
    }
    if (p->failed) return;
    D2CListen w;
    memset(&w, 0, sizeof w);
    w.p = p;
    w.cb = cb;
    d2c_listen_add(w);
    d2c_arm_exit();
}

#if defined(__aarch64__)
__attribute__((naked)) D2C_NO_ASAN
void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
    __asm__(
        "mov x9, sp\n"
        "mov sp, x0\n"
        "stp x9, x30, [sp, #-16]!\n"
        "mov x0, x2\n"
        "blr x1\n"
        "ldp x9, x30, [sp], #16\n"
        "mov sp, x9\n"
        "ret\n");
}
#elif defined(__x86_64__)
__attribute__((naked)) D2C_NO_ASAN
void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
    __asm__(
        "movq %rsp, %rax\n"
        "movq %rdi, %rsp\n"
        "andq $-16, %rsp\n"
        "pushq %rax\n"
        "subq $8, %rsp\n"
        "movq %rdx, %rdi\n"
        "callq *%rsi\n"
        "addq $8, %rsp\n"
        "popq %rsp\n"
        "ret\n");
}
#elif defined(__arm__)
__attribute__((naked)) D2C_NO_ASAN
void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
    __asm__(
        "mov r3, sp\n"
        "mov sp, r0\n"
        "push {r3, lr}\n"
        "mov r0, r2\n"
        "blx r1\n"
        "pop {r3, lr}\n"
        "mov sp, r3\n"
        "bx lr\n");
}
#else
D2C_NO_ASAN void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
    (void)top;
    fn(arg);
}
#endif

static void d2c_save_pins(D2CFiber* f) {
    int depth = d2c_pin_n;
    int n = depth - f->pin_base;
    if (n < 0) n = 0;
    if (n > f->saved_cap) {
        f->saved_cap = n < 8 ? 8 : n;
        f->saved_pins = (AnyGC***)d2c_xrealloc(f->saved_pins, sizeof(AnyGC**) * (size_t)f->saved_cap);
        f->saved_vals = (AnyGC**)d2c_xrealloc(f->saved_vals, sizeof(AnyGC*) * (size_t)f->saved_cap);
    }
    for (int i = 0; i < n; i++) {
        AnyGC** slot = d2c_pin_at[f->pin_base + i];
        f->saved_pins[i] = slot;
        f->saved_vals[i] = slot != NULL ? *slot : NULL;
    }
    f->saved_n = n;
    f->ex_frame = g_ex_frame;
    d2c_pin_n = f->pin_base;
    g_ex_frame = f->ex_base;
}

static void d2c_restore_pins(D2CFiber* f) {
    for (int i = 0; i < f->saved_n; i++) d2c_pin_at[f->pin_base + i] = f->saved_pins[i];
    d2c_pin_n = f->pin_base + f->saved_n;
    g_ex_frame = f->ex_frame;
    f->saved_n = 0;
}

static D2C_NO_ASAN void d2c_fiber_entry(void* vp) {
    D2CFiber* f = (D2CFiber*)vp;
#ifdef D2C_ASAN
    __sanitizer_finish_switch_fiber(NULL, &f->caller_bottom, &f->caller_size);
#endif
    f->pin_base = d2c_pin_n;
    f->ex_base = g_ex_frame;
    f->fn(f->arg);
    f->done = 1;
#ifdef D2C_ASAN
    if (f->caller_bottom != NULL) {
        __sanitizer_start_switch_fiber(NULL, f->caller_bottom, f->caller_size);
    }
#endif
    longjmp(f->caller, 1);
}

static D2C_NO_ASAN void d2c_fiber_enter(D2CFiber* f) {
    if (f == NULL || f->done) return;
    f->queued = 0;
    D2CFiber* prev = g_fiber;
    g_fiber = f;
#ifdef D2C_ASAN
    __sanitizer_start_switch_fiber(&f->asan_fake, f->stack, f->stack_size);
#endif
    if (setjmp(f->caller) == 0) {
        if (!f->started) {
            f->started = 1;
            uintptr_t top = ((uintptr_t)f->stack + f->stack_size - 64u) & ~(uintptr_t)15u;
            d2c_call_on_stack((void*)top, d2c_fiber_entry, f);
        } else {
            longjmp(f->resume, 1);
        }
    }
#ifdef D2C_ASAN
    __sanitizer_finish_switch_fiber(f->asan_fake, NULL, NULL);
#endif
    g_fiber = prev;
}

static void d2c_fiber_enter_task(void* vp) {
    D2CFiber* f = (D2CFiber*)vp;
    d2c_fiber_enter(f);
    if (f->done) {
        D2CFiber** link = &g_live_fibers;
        while (*link != NULL) {
            if (*link == f) { *link = f->live_next; break; }
            link = &(*link)->live_next;
        }
        d2c_free(f->saved_pins);
        d2c_free(f->saved_vals);
        d2c_free(f->arg);
        d2c_free(f->stack);
        d2c_free(f);
    }
}

void* d2c_alloc_args(size_t n) { return d2c_xzalloc(n == 0 ? 1 : n); }

Promise* d2c_current_promise(void) {
    if (g_fiber != NULL && g_fiber->promise != NULL) return g_fiber->promise;
    return promise_new();
}

Promise* d2c_async_start(D2CAsyncThunk fn, void* arg, size_t arg_bytes) {
    D2CFiber* f = (D2CFiber*)d2c_xzalloc(sizeof(D2CFiber));
    f->stack_size = D2C_FIBER_STACK;
    f->stack = d2c_xzalloc(f->stack_size);
    f->fn = fn;
    f->arg = arg;
    f->arg_bytes = arg_bytes;
    f->promise = promise_new();
    f->live_next = g_live_fibers;
    g_live_fibers = f;
    d2c_wake_fiber(f);
    d2c_arm_exit();
    return f->promise;
}

static D2C_NO_ASAN int d2c_suspend_for(Promise* p) {
    D2CFiber* f = g_fiber;
    if (f == NULL) return 0;
#ifdef D2C_ASAN
    if (f->caller_bottom != NULL) {
        __sanitizer_start_switch_fiber(&f->asan_fake, f->caller_bottom, f->caller_size);
    }
#endif
    if (setjmp(f->resume) == 0) {
        d2c_listen_fiber(p, f);
        d2c_save_pins(f);
        longjmp(f->caller, 1);
    }
#ifdef D2C_ASAN
    __sanitizer_finish_switch_fiber(NULL, NULL, NULL);
#endif
    d2c_restore_pins(f);
    return 1;
}

__attribute__((weak)) D2C_NO_ASAN
DVal sm_await(Promise* p) {
    if (p == NULL) {
        dart_throw_kind(DART_EX_STATE, string_lit("sm_await: null promise"));
        return dval_null();
    }
    if (p->base.classInfo != &Promise_info) return unbox_val((AnyGC*)p);
    if (!p->done && !p->failed) {
        if (g_fiber != NULL) d2c_suspend_for(p);
        else d2c_pump(p);
    }
    if (p->failed) d2c_throw_error(p->errorObj);
    if (p->done) return p->value;
    dart_throw_kind(DART_EX_STATE, string_lit("sm_await: not completed"));
    return dval_null();
}

void d2c_mark_scheduler(int flag) {
    d2c_mark_conservative(g_scan_p, g_scan_n, flag);
    for (int i = 0; i < g_task_n; i++) {
        D2CTask t = g_tasks[(g_task_head + i) % g_task_cap];
        d2c_mark_conservative(t.arg, t.arg_bytes, flag);
    }
    for (int i = 0; i < g_listen_n; i++) {
        d2c_mark_child(g_listen[i].p, flag);
        d2c_mark_child(g_listen[i].cb, flag);
        d2c_mark_child(g_listen[i].next, flag);
    }
    for (D2CFiber* f = g_live_fibers; f != NULL; f = f->live_next) {
        d2c_mark_child(f->promise, flag);
        d2c_mark_conservative(f->arg, f->arg_bytes, flag);
#ifdef D2C_ASAN
        if (f != g_fiber && f->stack != NULL) {
            __asan_unpoison_memory_region(f->stack, f->stack_size);
        }
#endif
        d2c_mark_conservative(f->stack, f->stack_size, flag);
        for (int i = 0; i < f->saved_n; i++) d2c_mark_child(f->saved_vals[i], flag);
    }
}

void d2c_set_type_names(AnyGC* obj, int n, const char* const* names) {
    if (obj == NULL) return;
    if (n > 8) n = 8;
    if (n < 0) n = 0;
    for (int i = 0; i < g_types_n; i++) {
        if (g_types[i].obj != obj) continue;
        g_types[i].n = n;
        for (int k = 0; k < n; k++) g_types[i].name[k] = names != NULL ? names[k] : "";
        return;
    }
    if (g_types_n == g_types_cap) {
        g_types_cap = g_types_cap == 0 ? 16 : g_types_cap * 2;
        g_types = (D2CTypes*)d2c_xrealloc(g_types, sizeof(D2CTypes) * (size_t)g_types_cap);
    }
    D2CTypes* t = &g_types[g_types_n++];
    memset(t, 0, sizeof *t);
    t->obj = obj;
    t->n = n;
    for (int k = 0; k < n; k++) t->name[k] = names != NULL ? names[k] : "";
}

const char* d2c_type_arg(AnyGC* obj, int index) {
    if (obj == NULL || index < 0) return "";
    for (int i = 0; i < g_types_n; i++) {
        if (g_types[i].obj != obj || index >= g_types[i].n) continue;
        const char* s = g_types[i].name[index];
        return s != NULL ? s : "";
    }
    return "";
}

void d2c_forget_types(AnyGC* obj) {
    int kept = 0;
    for (int i = 0; i < g_types_n; i++) {
        if (g_types[i].obj == obj) continue;
        g_types[kept++] = g_types[i];
    }
    g_types_n = kept;
}

const char* d2c_type_apply(const char* raw, int n, const char* const* args) {
    size_t len = strlen(raw != NULL ? raw : "") + 2;
    for (int i = 0; i < n; i++) len += strlen(args != NULL && args[i] != NULL ? args[i] : "") + 2;
    char* buf = (char*)d2c_xalloc(len + 1);
    size_t k = 0;
    const char* base = raw != NULL ? raw : "";
    while (*base) buf[k++] = *base++;
    buf[k++] = '<';
    for (int i = 0; i < n; i++) {
        if (i) { buf[k++] = ','; buf[k++] = ' '; }
        const char* a = args != NULL && args[i] != NULL ? args[i] : "";
        while (*a) buf[k++] = *a++;
    }
    buf[k++] = '>';
    buf[k] = '\0';
    return buf;
}

__attribute__((weak))
void async_state_machine_complete_with(void* self, DVal value) {
    D2C_SM* sm = (D2C_SM*)self;
    if (sm == NULL || sm->promise == NULL) return;
    if (value.kind == 5) value = unbox_val(value.as.obj);
    sm->promise->done = 1;
    sm->promise->failed = 0;
    sm->promise->value = value;
}

__attribute__((weak))
void async_state_machine_complete_with_error(void* self, AnyGC* error) {
    D2C_SM* sm = (D2C_SM*)self;
    if (sm == NULL || sm->promise == NULL) return;
    promise_fail(sm->promise, error);
}

__attribute__((weak))
Promise* async_state_machine_start(void* self) {
    D2C_SM* sm = (D2C_SM*)self;
    if (sm == NULL) return NULL;
    /* 生成的构造函数不分配 Promise，字段是空的。调度器要的就是这块。 */
    if (sm->promise == NULL) sm->promise = promise_new();
    if (g_active_n < D2C_Q) {
        int seen = 0;
        for (int i = 0; i < g_active_n; i++) if (g_active[i] == (AnyGC*)sm) seen = 1;
        if (!seen) g_active[g_active_n++] = (AnyGC*)sm;
    }
    return sm->promise;
}

static String d2c_format(const char* fmt, ...) {
    char buf[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return string_from_bytes(buf, strlen(buf));
}

String double_to_string_as_fixed(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    if (fracDigits > 16) fracDigits = 16;
    return d2c_format("%.*f", (int)fracDigits, value);
}

String double_to_string_as_precision(double value, int64_t precision) {
    if (precision <= 0) precision = 1;
    if (precision > 16) precision = 16;
    return d2c_format("%.*g", (int)precision, value);
}

String double_to_string_as_exponential(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    if (fracDigits > 16) fracDigits = 16;
    char buf[48];
    snprintf(buf, sizeof buf, "%.*e", (int)fracDigits, value);
    char* e = strchr(buf, 'e');
    if (e != NULL && (e[1] == '+' || e[1] == '-')) {
        char* digits = e + 2;
        char* nz = digits;
        while (nz[0] == '0' && nz[1] != '\0') nz++;
        memmove(digits, nz, strlen(nz) + 1);
    }
    return string_intern_c_str(buf);
}

String int_to_radix_string(int64_t value, int64_t radix) {
    if (radix < 2 || radix > 36) {
        dart_throw_kind(DART_EX_ARGUMENT, string_lit("Radix out of range"));
        return string_lit("");
    }
    if (value == 0) return string_lit("0");
    const char* digits = "0123456789abcdefghijklmnopqrstuvwxyz";
    int negative = value < 0;
    uint64_t u = negative ? (uint64_t)(-(value + 1)) + 1 : (uint64_t)value;
    char buf[66];
    int idx = 0;
    while (u > 0 && idx < 64) {
        buf[idx++] = digits[u % (uint64_t)radix];
        u /= (uint64_t)radix;
    }
    if (negative) buf[idx++] = '-';
    for (int i = 0; i < idx / 2; i++) {
        char tmp = buf[i];
        buf[i] = buf[idx - 1 - i];
        buf[idx - 1 - i] = tmp;
    }
    return string_from_bytes(buf, (size_t)idx);
}

String string_from_char_code(int64_t code) {
    char c = (char)code;
    return string_from_bytes(&c, 1);
}

/* Dart 的 parse 允许首尾空白，其余字符必须整体合法；0x 前缀按十六进制。 */
static bool parse_tail_ok(const char* end) {
    while (*end == ' ' || *end == '\t' || *end == '\n' || *end == '\r') end++;
    return *end == '\0';
}

int64_t int_parse(String s) {
    const char* p = string_chars(s);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    const char* digits = p + (*p == '-' || *p == '+');
    int base = digits[0] == '0' && (digits[1] == 'x' || digits[1] == 'X') ? 16 : 10;
    char* end = NULL;
    long long v = strtoll(p, &end, base);
    if (end == p || !parse_tail_ok(end) || *digits == ' ')
        dart_throw_kind(DART_EX_FORMAT, string_lit(base == 16 ? "Invalid radix-16 number" : "Invalid radix-10 number"));
    return (int64_t)v;
}

double double_parse(String s) {
    const char* p = string_chars(s);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    char* end = NULL;
    double v = strtod(p, &end);
    if (end == p || !parse_tail_ok(end)) dart_throw_kind(DART_EX_FORMAT, string_lit("Invalid double"));
    return v;
}

