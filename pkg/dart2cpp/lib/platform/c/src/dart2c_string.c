/* dart2c_string.c — 字符串驻留池。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
/* ── 字符串池 ── */

/* 字符紧跟节点分配，entry.data 指向节点后面的字节。一次分配，C 和 C++ 都合法。 */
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

/* entry == NULL 表示 Dart 的 null String；"" 统一指向这个空条目。 */
static char g_empty_chars[1];
static DStrEntry g_empty_entry = {g_empty_chars, 0};

static String dstr_intern(const char* s, size_t n) {
    String out;
    out.entry = NULL;
    if (s == NULL) return out;
    if (n == 0) {
        out.entry = &g_empty_entry;
        return out;
    }
    size_t h = dstr_hash(s, n);
    DStrNode** bucket = &g_buckets[h & (DSTR_BUCKETS - 1)];
    for (DStrNode* it = *bucket; it != NULL; it = it->next) {
        if (it->hash == h && it->entry.length == n &&
            memcmp(it->entry.data, s, n) == 0) {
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

String string_null(void) {
    String s;
    s.entry = NULL;
    return s;
}
bool string_is_null(String s) { return s.entry == NULL; }

static const uint64_t k_null_f64_bits = 0x7FF8D2C0DEAD0001ULL;
double d2c_null_f64(void) {
    double d;
    memcpy(&d, &k_null_f64_bits, sizeof d);
    return d;
}
bool d2c_isnull_f64(double x) {
    uint64_t u;
    memcpy(&u, &x, sizeof u);
    return u == k_null_f64_bits;
}

String string_intern_c_str(const char* s) {
    if (s == NULL) {
        String empty;
        empty.entry = NULL;
        return empty;
    }
    return dstr_intern(s, strlen(s));
}

/* 按地址缓存字面量；命中时仍核对内容，误传栈缓冲区也只是退化成一次查池。 */
String string_lit(const char* s) {
    String empty;
    empty.entry = NULL;
    if (s == NULL) return empty;
    unsigned slot = (unsigned)(((uintptr_t)s >> 3) & (DSTR_LIT_N - 1));
    if (g_lit[slot].p == s && g_lit[slot].s.entry != NULL && strcmp(g_lit[slot].s.entry->data, s) == 0)
        return g_lit[slot].s;
    String out = dstr_intern(s, strlen(s));
    g_lit[slot].p = s;
    g_lit[slot].s = out;
    return out;
}

const char* string_chars(String s) {
    return s.entry != NULL ? s.entry->data : "";
}

bool string_equals_impl(String a, String b) {
    if (a.entry == b.entry) return true;
    if (a.entry == NULL || b.entry == NULL) return false;
    if (a.entry->length != b.entry->length) return false;
    return memcmp(a.entry->data, b.entry->data, a.entry->length) == 0;
}

/* 插值里的 null String 按 Dart 输出 "null"。 */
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
            continue;
        }
        memcpy(buf + at, parts[i].entry->data, parts[i].entry->length);
        at += parts[i].entry->length;
    }
    buf[at] = '\0';
    String out = dstr_intern(buf, at);
    d2c_free(buf);
    return out;
}

String string_plus_impl(String a, String b) {
    String parts[2] = {a, b};
    return dstr_join(2, parts);
}

String string_plus3_impl(String a, String b, String c) {
    String parts[3] = {a, b, c};
    return dstr_join(3, parts);
}

String string_plus_n(int n, const String* parts) {
    return dstr_join(n, parts);
}

void print_string(String s) {
    if (s.entry != NULL) d2c_platform_write(1, s.entry->data, s.entry->length);
    else d2c_platform_write(1, "null", 4);
    d2c_platform_write(1, "\n", 1);
}

