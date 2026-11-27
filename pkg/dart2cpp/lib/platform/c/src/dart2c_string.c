/* dart2c_string.c — 字符串驻留池、字符串操作、数字格式化/解析、StringBuffer、RegExp、print。
 * 由 dart2c.c 包含，不是独立翻译单元。 */

/* ── 字符串池 ── */
typedef struct DStrNode {
    DStrEntry entry;
    size_t hash;
    struct DStrNode* next;
} DStrNode;

#define DSTR_BUCKETS 1024
static DStrNode* g_buckets[DSTR_BUCKETS];

static size_t dstr_hash(const char* s, size_t n) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < n; i++) {
        h ^= (unsigned char)s[i];
        h *= 1099511628211ULL;
    }
    return (size_t)(h ^ (h >> 32));
}

static char g_empty_chars[1];
static DStrEntry g_empty_entry = {g_empty_chars, 0};

static String dstr_intern(const char* s, size_t n) {
    String out = {NULL};
    if (s == NULL) return out;
    if (n == 0) { out.entry = &g_empty_entry; return out; }
    size_t h = dstr_hash(s, n);
    DStrNode** bucket = &g_buckets[h & (DSTR_BUCKETS - 1)];
    for (DStrNode* it = *bucket; it != NULL; it = it->next) {
        if (it->hash == h && it->entry.length == n && memcmp(it->entry.data, s, n) == 0) {
            out.entry = &it->entry;
            return out;
        }
    }
    DStrNode* node = (DStrNode*)d2c_xalloc(sizeof(DStrNode) + n + 1);
    node->entry.data = (char*)(node + 1);
    memcpy(node->entry.data, s, n);
    node->entry.data[n] = '\0';
    node->entry.length = n;
    node->hash = h;
    node->next = *bucket;
    *bucket = node;
    out.entry = &node->entry;
    return out;
}

enum { DSTR_LIT_N = 256 };
static struct { const char* p; String s; } g_lit[DSTR_LIT_N];

String string_null(void) { String s = {NULL}; return s; }
bool string_is_null(String s) { return s.entry == NULL; }
String string_id(String s) { return s; }

static const uint64_t k_null_f64_bits = 0x7FF8D2C0DEAD0001ULL;
double d2c_null_f64(void) { double d; memcpy(&d, &k_null_f64_bits, sizeof d); return d; }
bool d2c_isnull_f64(double x) { uint64_t u; memcpy(&u, &x, sizeof u); return u == k_null_f64_bits; }

static String string_intern_c_str(const char* s) {
    return s == NULL ? string_null() : dstr_intern(s, strlen(s));
}

String string_lit(const char* s) {
    if (s == NULL) return string_null();
    unsigned slot = (unsigned)(((uintptr_t)s >> 3) & (DSTR_LIT_N - 1));
    if (g_lit[slot].p == s && g_lit[slot].s.entry != NULL && strcmp(g_lit[slot].s.entry->data, s) == 0)
        return g_lit[slot].s;
    String out = dstr_intern(s, strlen(s));
    g_lit[slot].p = s;
    g_lit[slot].s = out;
    return out;
}

const char* string_chars(String s) { return s.entry != NULL ? s.entry->data : ""; }

bool string_equals_impl(String a, String b) {
    if (a.entry == b.entry) return true;
    if (a.entry == NULL || b.entry == NULL || a.entry->length != b.entry->length) return false;
    return memcmp(a.entry->data, b.entry->data, a.entry->length) == 0;
}

static String dstr_join(int n, const String* parts) {
    size_t total = 0;
    for (int i = 0; i < n; i++) total += parts[i].entry != NULL ? parts[i].entry->length : 4;
    if (total == 0) return string_lit("");
    char* buf = (char*)d2c_xalloc(total + 1);
    size_t at = 0;
    for (int i = 0; i < n; i++) {
        if (parts[i].entry == NULL) {
            memcpy(buf + at, "null", 4);
            at += 4;
        } else {
            memcpy(buf + at, parts[i].entry->data, parts[i].entry->length);
            at += parts[i].entry->length;
        }
    }
    buf[at] = '\0';
    String out = dstr_intern(buf, at);
    d2c_free(buf);
    return out;
}

String string_plus_impl(String a, String b) { String p[2] = {a, b}; return dstr_join(2, p); }
String string_plus3_impl(String a, String b, String c) { String p[3] = {a, b, c}; return dstr_join(3, p); }
String string_plus_n(int n, const String* parts) { return dstr_join(n, parts); }

void print_string(String s) {
    if (s.entry != NULL) d2c_platform_write(1, s.entry->data, s.entry->length);
    else d2c_platform_write(1, "null", 4);
    d2c_platform_write(1, "\n", 1);
}

/* ── 基本类型转字符串 ── */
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
        snprintf(out + at, sizeof out - (size_t)at, "e%c%d", exp10 < 0 ? '-' : '+', exp10 < 0 ? -exp10 : exp10);
    } else if (exp10 >= 0) {
        for (int i = 0; i <= exp10; i++) out[at++] = i < nd ? digits[i] : '0';
        out[at++] = '.';
        if (nd > exp10 + 1) for (int i = exp10 + 1; i < nd; i++) out[at++] = digits[i];
        else out[at++] = '0';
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
    return dstr_join(3, parts);
}
String object_to_string_value(DVal v) { return dval_as_str(v); }

/* ── 字符串方法 ── */
bool string_is_empty(String s)  { return s.entry == NULL || s.entry->length == 0; }
int64_t string_length(String s) { return s.entry == NULL ? 0 : (int64_t)s.entry->length; }
int string_code_unit(String s, int64_t i) {
    if (s.entry == NULL || i < 0 || (size_t)i >= s.entry->length) return 0;
    return (unsigned char)s.entry->data[i];
}
int64_t string_code_unit_at_impl(String s, int64_t index) { return string_code_unit(s, index); }
String string_from_char(int c) { char buf[1] = {(char)c}; return dstr_intern(buf, 1); }
String string_from_char_code(int64_t code) { return string_from_char((int)code); }
String string_from_bytes(const char* p, size_t n) { return (p == NULL || n == 0) ? string_lit("") : dstr_intern(p, n); }
String string_from_char_codes(AnyGC* list) {
    List* xs = (List*)list;
    if (xs == NULL || xs->data == NULL || xs->data->length <= 0) return string_lit("");
    int n = xs->data->length;
    char* buf = (char*)d2c_xalloc((size_t)n);
    for (int i = 0; i < n; i++) buf[i] = (char)dval_as_i64(xs->data->items[i]);
    String s = dstr_intern(buf, (size_t)n);
    d2c_free(buf);
    return s;
}
int64_t string_index_of(String s, String sub) {
    const char* h = string_chars(s);
    const char* at = strstr(h, string_chars(sub));
    return at == NULL ? -1 : (int64_t)(at - h);
}
int64_t string_last_index_of_impl(String s, String pat, int64_t from) {
    if (s.entry == NULL || pat.entry == NULL) return -1;
    size_t n = s.entry->length, pl = pat.entry->length;
    if (pl == 0) return from < 0 ? (int64_t)n : (from > (int64_t)n ? (int64_t)n : from);
    if (pl > n) return -1;
    int64_t start = (from < 0 || from > (int64_t)(n - pl)) ? (int64_t)(n - pl) : from;
    for (int64_t i = start; i >= 0; i--) {
        if (memcmp(s.entry->data + i, pat.entry->data, pl) == 0) return i;
    }
    return -1;
}
String string_substring_len(String s, int64_t start, int64_t len) {
    if (s.entry == NULL || start < 0 || len <= 0 || (size_t)start >= s.entry->length) return string_lit("");
    size_t n = (size_t)len;
    if ((size_t)start + n > s.entry->length) n = s.entry->length - (size_t)start;
    return dstr_intern(s.entry->data + start, n);
}
String string_substring(String s, int64_t start) {
    if (s.entry == NULL || start < 0 || (size_t)start >= s.entry->length) return string_lit("");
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
    String out = dstr_intern(buf, s.entry->length);
    d2c_free(buf);
    return out;
}
String string_to_upper_case_impl(String s) { return dstr_map_chars(s, 1); }
String string_to_lower_case_impl(String s) { return dstr_map_chars(s, 0); }

static bool is_ws(char c) { return c == ' ' || c == '\n' || c == '\t' || c == '\r'; }
static String dstr_trim_bits(String s, int mask) {
    if (s.entry == NULL) return s;
    size_t b = 0, e = s.entry->length;
    if (mask & 1) while (b < e && is_ws(s.entry->data[b])) b++;
    if (mask & 2) while (e > b && is_ws(s.entry->data[e - 1])) e--;
    return dstr_intern(s.entry->data + b, e - b);
}
String string_trim_left_impl(String s)  { return dstr_trim_bits(s, 1); }
String string_trim_right_impl(String s) { return dstr_trim_bits(s, 2); }
String string_trim(String s)            { return dstr_trim_bits(s, 3); }

String string_replace_first_impl(String s, String from, String to, int64_t start) {
    if (s.entry == NULL || from.entry == NULL || from.entry->length == 0) return s;
    if (start < 0) start = 0;
    size_t n = s.entry->length, fl = from.entry->length;
    size_t tl = to.entry != NULL ? to.entry->length : 0;
    if ((size_t)start > n || fl > n) return s;
    for (size_t i = (size_t)start; i + fl <= n; i++) {
        if (memcmp(s.entry->data + i, from.entry->data, fl) != 0) continue;
        size_t outn = n - fl + tl;
        char* buf = (char*)d2c_xalloc(outn + 1);
        memcpy(buf, s.entry->data, i);
        if (tl > 0) memcpy(buf + i, to.entry->data, tl);
        memcpy(buf + i + tl, s.entry->data + i + fl, n - (i + fl));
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
    memcpy(buf, s.entry->data, (size_t)start);
    if (rl > 0) memcpy(buf + start, repl.entry->data, rl);
    memcpy(buf + (size_t)start + rl, s.entry->data + end, n - (size_t)end);
    String out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}
String string_pad_impl(String s, int64_t width, String pad, int left) {
    size_t n = s.entry != NULL ? s.entry->length : 0;
    if (width <= (int64_t)n) return s;
    size_t pl = (pad.entry != NULL && pad.entry->length > 0) ? pad.entry->length : 1;
    const char* ps = (pad.entry != NULL && pad.entry->length > 0) ? pad.entry->data : " ";
    size_t need = (size_t)width - n, outn = n + need;
    char* buf = (char*)d2c_xalloc(outn + 1);
    size_t pad_off = left ? 0 : n;
    size_t txt_off = left ? need : 0;
    if (n > 0) memcpy(buf + txt_off, s.entry->data, n);
    for (size_t at = 0; at < need; ) {
        size_t c = (at + pl > need) ? (need - at) : pl;
        memcpy(buf + pad_off + at, ps, c);
        at += c;
    }
    String out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}
String string_replace_all_pattern(String s, String from, String to) {
    if (from.entry == NULL || from.entry->length == 0) return s;
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t fn = from.entry->length;
    size_t tn = to.entry == NULL ? 0 : to.entry->length;
    size_t cap = hn + 1, n = 0, i = 0;
    char* buf = (char*)d2c_xalloc(cap);
    while (i < hn) {
        if (i + fn <= hn && memcmp(h + i, from.entry->data, fn) == 0) {
            if (n + tn + 1 > cap) { cap = (n + tn + 1) * 2; buf = (char*)d2c_xrealloc(buf, cap); }
            if (tn > 0) memcpy(buf + n, string_chars(to), tn);
            n += tn;
            i += fn;
        } else {
            if (n + 2 > cap) { cap *= 2; buf = (char*)d2c_xrealloc(buf, cap); }
            buf[n++] = h[i++];
        }
    }
    String out = dstr_intern(buf, n);
    d2c_free(buf);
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
    for (size_t i = 0; i <= hn; ) {
        const char* at = strstr(h + i, string_chars(sep));
        size_t end = at == NULL ? hn : (size_t)(at - h);
        darray_push(out->data, dval_str_impl(dstr_intern(h + i, end - i)));
        if (at == NULL) break;
        i = end + sn;
    }
    return out;
}

/* ── StringBuffer ── */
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
    .typeName = "StringBuffer", .destroy = string_buffer_destroy, .toString = string_buffer_to_string,
};
StringBuffer* string_buffer_init(StringBuffer* self) {
    if (self == NULL) return NULL;
    self->base.classInfo = &StringBuffer_classInfo;
    self->data = NULL;
    self->length = 0;
    return self;
}
void string_buffer_write(StringBuffer* b, String s) {
    if (b == NULL) return;
    size_t n = s.entry == NULL ? 0 : s.entry->length;
    size_t old = b->length < 0 ? 0 : (size_t)b->length;
    char* next = (char*)d2c_xrealloc(b->data, old + n + 1);
    if (n > 0) memcpy(next + old, s.entry->data, n);
    next[old + n] = '\0';
    b->data = next;
    b->length = (int)(old + n);
}
void string_buffer_writeln(StringBuffer* sb, String value) {
    string_buffer_write(sb, value);
    string_buffer_write(sb, string_lit("\n"));
}

/* ── 数字格式化与解析 ── */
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
    if (radix < 2 || radix > 36) dart_throw_kind(DART_EX_ARGUMENT, string_lit("Radix out of range"));
    if (value == 0) return string_lit("0");
    const char* digits = "0123456789abcdefghijklmnopqrstuvwxyz";
    int negative = value < 0;
    uint64_t u = negative ? (uint64_t)(-(value + 1)) + 1 : (uint64_t)value;
    char buf[66];
    int idx = 0;
    while (u > 0 && idx < 64) { buf[idx++] = digits[u % (uint64_t)radix]; u /= (uint64_t)radix; }
    if (negative) buf[idx++] = '-';
    for (int i = 0; i < idx / 2; i++) { char tmp = buf[i]; buf[i] = buf[idx - 1 - i]; buf[idx - 1 - i] = tmp; }
    return string_from_bytes(buf, (size_t)idx);
}
static bool parse_tail_ok(const char* end) {
    while (is_ws(*end)) end++;
    return *end == '\0';
}
int64_t int_parse(String s) {
    const char* p = string_chars(s);
    while (is_ws(*p)) p++;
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
    while (is_ws(*p)) p++;
    char* end = NULL;
    double v = strtod(p, &end);
    if (end == p || !parse_tail_ok(end)) dart_throw_kind(DART_EX_FORMAT, string_lit("Invalid double"));
    return v;
}

/* ── 精简 RegExp 引擎 ── */
RegExp* dregexp_new(String pattern, bool multiLine, bool caseSensitive, bool unicode, bool dotAll) {
    RegExp* re = (RegExp*)gc_alloc(sizeof(RegExp), NULL);
    re->pattern = pattern;
    re->multiLine = multiLine;
    re->caseSensitive = caseSensitive;
    re->unicode = unicode;
    re->dotAll = dotAll;
    return re;
}

typedef struct Rx {
    const char* p; size_t pn;
    const char* s; size_t sn;
    int cs; int dotAll;
} Rx;

static int rx_fold(int cs, unsigned char c) { return (!cs && c >= 'A' && c <= 'Z') ? c - 'A' + 'a' : c; }
static int rx_eq(int cs, unsigned char a, unsigned char b) { return rx_fold(cs, a) == rx_fold(cs, b); }
static int rx_ws(unsigned char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == '\v'; }
static int rx_wd(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}
static size_t rx_class_end(const char* p, size_t i, size_t n) {
    if (i < n && p[i] == '^') i++;
    while (i < n && p[i] != ']') i += (p[i] == '\\' && i + 1 < n) ? 2 : 1;
    return i < n && p[i] == ']' ? i + 1 : i;
}
static int rx_escape_match(int cs, char e, unsigned char ch) {
    if (e == 's') return rx_ws(ch);
    if (e == 'S') return !rx_ws(ch);
    if (e == 'd') return ch >= '0' && ch <= '9';
    if (e == 'w') return rx_wd(ch);
    return rx_eq(cs, ch, (unsigned char)e);
}
static int rx_class_match(Rx* r, size_t a, size_t b, unsigned char ch) {
    int neg = 0, ok = 0;
    size_t i = a;
    if (i < b && r->p[i] == '^') { neg = 1; i++; }
    while (i < b && r->p[i] != ']') {
        if (r->p[i] == '\\' && i + 1 < b) {
            ok = ok || rx_escape_match(r->cs, r->p[i + 1], ch);
            i += 2;
        } else if (i + 2 < b && r->p[i + 1] == '-' && r->p[i + 2] != ']') {
            unsigned char lo = (unsigned char)rx_fold(r->cs, (unsigned char)r->p[i]);
            unsigned char hi = (unsigned char)rx_fold(r->cs, (unsigned char)r->p[i + 2]);
            unsigned char c2 = (unsigned char)rx_fold(r->cs, ch);
            if (c2 >= lo && c2 <= hi) ok = 1;
            i += 3;
        } else {
            if (rx_eq(r->cs, ch, (unsigned char)r->p[i])) ok = 1;
            i++;
        }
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
        return (span > pi && r->p[span - 1] == ')') ? rx_rec(r, pi + 1, span - 1, si, next_si) : 0;
    }
    if (si >= r->sn) return 0;
    if (c == '[') {
        size_t endc = rx_class_end(r->p, pi + 1, pn);
        if (!rx_class_match(r, pi + 1, endc, (unsigned char)r->s[si])) return 0;
    } else if (c == '\\' && pi + 1 < pn) {
        if (!rx_escape_match(r->cs, r->p[pi + 1], (unsigned char)r->s[si])) return 0;
    } else if (c == '.') {
        if (!r->dotAll && r->s[si] == '\n') return 0;
    } else if (!rx_eq(r->cs, (unsigned char)r->s[si], (unsigned char)c)) {
        return 0;
    }
    *next_si = si + 1;
    return 1;
}
static int rx_rec(Rx* r, size_t pi, size_t pn, size_t si, size_t* end) {
    size_t bar = rx_top_bar(r, pi, pn);
    if (bar != (size_t)-1) return rx_rec(r, pi, bar, si, end) || rx_rec(r, bar + 1, pn, si, end);
    if (pi >= pn) { *end = si; return 1; }
    size_t atom = rx_atom_span(r, pi, pn), after = atom;
    char q = 0;
    if (after < pn && (r->p[after] == '*' || r->p[after] == '+' || r->p[after] == '?')) { q = r->p[after++]; }
    if (q == 0) {
        size_t nsi = si;
        return rx_one(r, pi, pn, si, &nsi) && rx_rec(r, after, pn, nsi, end);
    }
    if (q == '?') {
        size_t nsi = si;
        if (rx_one(r, pi, pn, si, &nsi) && nsi != si && rx_rec(r, after, pn, nsi, end)) return 1;
        return rx_rec(r, after, pn, si, end);
    }
    size_t pos[256], cur = si;
    int npos = 0;
    pos[npos++] = si;
    while (npos < 256) {
        size_t nsi = cur;
        if (!rx_one(r, pi, pn, cur, &nsi) || nsi == cur) break;
        pos[npos++] = cur = nsi;
    }
    int min = q == '+' ? 1 : 0;
    for (int k = npos - 1; k >= min; k--) if (rx_rec(r, after, pn, pos[k], end)) return 1;
    return 0;
}
static int rx_at(RegExp* re, const char* s, size_t sn, size_t i, size_t* end) {
    if (re == NULL || re->pattern.entry == NULL) return 0;
    Rx r = {re->pattern.entry->data, re->pattern.entry->length, s, sn, re->caseSensitive, re->dotAll};
    return rx_rec(&r, 0, r.pn, i, end);
}

String string_replace_all_regexp(String s, RegExp* re, String to) {
    const char* h = string_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t tn = to.entry == NULL ? 0 : to.entry->length;
    size_t cap = hn + 16, n = 0, i = 0;
    char* buf = (char*)d2c_xalloc(cap);
    while (i < hn) {
        size_t end = i;
        if (rx_at(re, h, hn, i, &end) && end > i) {
            if (n + tn + 1 > cap) { cap = (n + tn + 16) * 2; buf = (char*)d2c_xrealloc(buf, cap); }
            if (tn > 0) memcpy(buf + n, string_chars(to), tn);
            n += tn;
            i = end;
        } else {
            if (n + 2 > cap) { cap *= 2; buf = (char*)d2c_xrealloc(buf, cap); }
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
    size_t i = 0, start = 0;
    while (i < hn) {
        size_t end = i;
        if (rx_at(re, h, hn, i, &end) && end > i) {
            darray_push(out->data, dval_str_impl(dstr_intern(h + start, i - start)));
            start = i = end;
        } else {
            i++;
        }
    }
    darray_push(out->data, dval_str_impl(dstr_intern(h + start, hn - start)));
    return out;
}
