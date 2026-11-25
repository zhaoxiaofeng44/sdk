#define DART2C_INTERNAL
#include "dart2c.h"

/* C 允许 const 的试探定义；C++ 里那是一次定义，必须和后面的定义同链接。 */
#ifdef __cplusplus
#define D2C_CONST extern const
#else
#define D2C_CONST static const
#endif

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <float.h>

/* ── 平台接口的默认（宿主）实现 ── */

#ifndef D2C_PLATFORM_CUSTOM
#include <time.h>

void* d2c_malloc(size_t n) { return malloc(n); }
void* d2c_realloc(void* p, size_t n) { return realloc(p, n); }
void d2c_free(void* p) { free(p); }
void d2c_platform_write(int stream, const char* s, size_t n) {
    FILE* f = stream == 2 ? stderr : stdout;
    fwrite(s, 1, n, f);
    if (stream != 2 && n > 0 && s[n - 1] == '\n') fflush(f);
}
int64_t d2c_platform_time_us(void) {
#if defined(TIME_UTC) && !defined(__cplusplus)
    struct timespec ts;
    if (timespec_get(&ts, TIME_UTC) == TIME_UTC)
        return (int64_t)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
#endif
    return (int64_t)time(NULL) * 1000000;
}
D2C_NORETURN void d2c_platform_exit(int code) {
    fflush(stdout);
    exit(code);
}
#endif

static void d2c_write_cstr(int stream, const char* s) { d2c_platform_write(stream, s, strlen(s)); }

D2C_NORETURN static void d2c_fatal(const char* what, const char* detail) {
    d2c_write_cstr(2, what);
    if (detail != NULL) d2c_write_cstr(2, detail);
    d2c_write_cstr(2, "\n");
    d2c_platform_exit(255);
}

static void* d2c_xalloc(size_t n) {
    void* p = d2c_malloc(n == 0 ? 1 : n);
    if (p == NULL) d2c_fatal("dart2c: out of memory", NULL);
    return p;
}
static void* d2c_xzalloc(size_t n) {
    void* p = d2c_xalloc(n);
    memset(p, 0, n);
    return p;
}
static void* d2c_xrealloc(void* p, size_t n) {
    void* q = d2c_realloc(p, n == 0 ? 1 : n);
    if (q == NULL) d2c_fatal("dart2c: out of memory", NULL);
    return q;
}

/* ── 字符串池 ── */

typedef struct DStrNode {
    DStrEntry entry;
    size_t hash;
    struct DStrNode* next;
} DStrNode;

#define DSTR_BUCKETS 256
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

static string dstr_intern(const char* s, size_t n) {
    string out;
    out.entry = NULL;
    if (s == NULL) return out;
    if (n == 0) {
        out.entry = &g_empty_entry;
        return out;
    }
    size_t h = dstr_hash(s, n);
    DStrNode** bucket = &g_buckets[h % DSTR_BUCKETS];
    for (DStrNode* it = *bucket; it != NULL; it = it->next) {
        if (it->hash == h && it->entry.length == n &&
            memcmp(it->entry.data, s, n) == 0) {
            out.entry = &it->entry;
            return out;
        }
    }
    DStrNode* node = (DStrNode*)d2c_xzalloc(sizeof(DStrNode));
    node->entry.data = (char*)d2c_xalloc(n + 1);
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
static struct { const char* p; string s; } g_lit[DSTR_LIT_N];

string dstr_null(void) {
    string s;
    s.entry = NULL;
    return s;
}
bool dstr_is_null(string s) { return s.entry == NULL; }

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

string dstr_cstr(const char* s) {
    if (s == NULL) {
        string empty;
        empty.entry = NULL;
        return empty;
    }
    return dstr_intern(s, strlen(s));
}

/* 按地址缓存字面量；命中时仍核对内容，误传栈缓冲区也只是退化成一次查池。 */
string dstr_lit(const char* s) {
    string empty;
    empty.entry = NULL;
    if (s == NULL) return empty;
    unsigned slot = (unsigned)(((uintptr_t)s >> 3) & (DSTR_LIT_N - 1));
    if (g_lit[slot].p == s && g_lit[slot].s.entry != NULL && strcmp(g_lit[slot].s.entry->data, s) == 0)
        return g_lit[slot].s;
    string out = dstr_intern(s, strlen(s));
    g_lit[slot].p = s;
    g_lit[slot].s = out;
    return out;
}

const char* dstr_chars(string s) {
    return s.entry != NULL ? s.entry->data : "";
}

bool dstr_eq_impl(string a, string b) {
    if (a.entry == b.entry) return true;
    if (a.entry == NULL || b.entry == NULL) return false;
    if (a.entry->length != b.entry->length) return false;
    return memcmp(a.entry->data, b.entry->data, a.entry->length) == 0;
}

/* 插值里的 null String 按 Dart 输出 "null"。 */
static string dstr_join(int n, const string* parts) {
    size_t total = 0;
    for (int i = 0; i < n; i++) total += parts[i].entry != NULL ? parts[i].entry->length : 4;
    if (total == 0) return dstr_lit("");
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
    string out = dstr_intern(buf, at);
    d2c_free(buf);
    return out;
}

string dstr_concat2_impl(string a, string b) {
    string parts[2] = {a, b};
    return dstr_join(2, parts);
}

string dstr_concat3_impl(string a, string b, string c) {
    string parts[3] = {a, b, c};
    return dstr_join(3, parts);
}

string dstr_concat_n(int n, const string* parts) {
    return dstr_join(n, parts);
}

void dart_print_str(string s) {
    if (s.entry != NULL) d2c_platform_write(1, s.entry->data, s.entry->length);
    else d2c_platform_write(1, "null", 4);
    d2c_platform_write(1, "\n", 1);
}

/* ── 非移动标记清除 ── */

typedef struct GcHeader {
    uint32_t size;
    AnyGC* next;
} GcHeader;

static AnyGC* g_objects = NULL;
static int g_mark = 1;

enum { D2C_FREE_N = 16 };
static GcHeader* g_free[D2C_FREE_N];

static int size_class(uint32_t size) {
    if (size == 0) size = 1;
    if (size > (16u << (D2C_FREE_N - 1))) return -1;
    uint32_t s = (size + 15u) & ~15u;
    int c = 0;
    uint32_t n = 16;
    while (n < s) {
        n <<= 1;
        c++;
    }
    return c;
}

static uint32_t class_bytes(int c) { return 16u << c; }

typedef struct Pin {
    AnyGC** slot;
} Pin;

static Pin* g_pins = NULL;
static int g_pin_n = 0;
static AnyGC** g_globals = NULL;
static int g_global_n = 0;
static int g_global_cap = 0;
static int g_pin_cap = 0;

static GcHeader* header_of(AnyGC* obj) {
    return ((GcHeader*)obj) - 1;
}

void* gc_alloc(size_t size, const ClassInfo* ci) {
    uint32_t need = size > 0xffffffffu ? 0xffffffffu : (uint32_t)size;
    int c = size_class(need);
    uint32_t bytes = c < 0 ? need : class_bytes(c);
    GcHeader* h = c >= 0 ? g_free[c] : NULL;
    if (h != NULL) {
        g_free[c] = (GcHeader*)h->next;
        memset(h, 0, sizeof(GcHeader) + bytes);
    } else {
        h = (GcHeader*)d2c_xzalloc(sizeof(GcHeader) + bytes);
    }
    h->size = bytes;
    AnyGC* obj = (AnyGC*)(h + 1);
    obj->classInfo = ci;
    obj->gcFlag = 0;
    h->next = g_objects;
    g_objects = obj;
    return obj;
}

void gc_destroy_free(AnyGC* obj) {
    if (obj == NULL) return;
    d2c_free(header_of(obj));
}

void* d2c_pin_slot(void* slot) {
    if (g_pin_n == g_pin_cap) {
        g_pin_cap = g_pin_cap == 0 ? 32 : g_pin_cap * 2;
        g_pins = (Pin*)d2c_xrealloc(g_pins, (size_t)g_pin_cap * sizeof(Pin));
    }
    g_pins[g_pin_n].slot = (AnyGC**)slot;
    g_pin_n++;
    return slot;
}

void d2c_unpin_cleanup(void* slot_ptr) {
    (void)slot_ptr;
    if (g_pin_n > 0) g_pin_n--;
}

void d2c_mark_child(void* p, int flag) {
    AnyGC* obj = (AnyGC*)p;
    if (obj == NULL || obj->gcFlag == flag) return;
    obj->gcFlag = flag;
    if (obj->classInfo != NULL && obj->classInfo->gcMark != NULL) {
        obj->classInfo->gcMark(obj, flag);
    }
}

static int count_objects(void) {
    int n = 0;
    for (AnyGC* it = g_objects; it != NULL; it = header_of(it)->next) n++;
    return n;
}

int d2c_pin_depth(void) { return g_pin_n; }
void d2c_keep(void* addr) { (void)addr; }

void* gc_allocate_global(void* obj) {
    if (obj == NULL) return obj;
    if (g_global_n == g_global_cap) {
        g_global_cap = g_global_cap == 0 ? 32 : g_global_cap * 2;
        g_globals = (AnyGC**)d2c_xrealloc(g_globals, (size_t)g_global_cap * sizeof(AnyGC*));
    }
    g_globals[g_global_n++] = (AnyGC*)obj;
    return obj;
}

/* throw 用户对象时保留对象本身，catch 里 `e as T` 能拿回原对象。 */
static AnyGC* g_ex_obj = NULL;

void gc_collect(void) {
    int flag = g_mark++;
    if (g_mark == 0) g_mark = 1;
    for (int i = 0; i < g_global_n; i++) d2c_mark_child(g_globals[i], flag);
    d2c_mark_child(g_ex_obj, flag);
    for (int i = 0; i < g_pin_n; i++) {
        AnyGC* obj = *(g_pins[i].slot);
        d2c_mark_child(obj, flag);
    }
    AnyGC** prev = &g_objects;
    AnyGC* it = g_objects;
    while (it != NULL) {
        GcHeader* h = header_of(it);
        AnyGC* next = h->next;
        if (it->gcFlag != flag) {
            *prev = next;
            if (it->classInfo != NULL && it->classInfo->destroy != NULL &&
                it->classInfo->destroy != gc_destroy_free) {
                it->classInfo->destroy(it);
            }
            int c = size_class(h->size);
            if (c < 0) {
                d2c_free(h);
            } else {
                h->next = (AnyGC*)g_free[c];
                g_free[c] = h;
            }
        } else {
            prev = &h->next;
        }
        it = next;
    }
}

int gc_report_alive(const char* label) {
    int alive = count_objects();
    char buf[96];
    int n = snprintf(buf, sizeof buf, "[GC:%s] alive=%d roots=%d\n",
                     label != NULL ? label : "", alive, g_pin_n);
    if (n > 0) d2c_platform_write(2, buf, (size_t)n < sizeof buf ? (size_t)n : sizeof buf - 1);
    return alive;
}

D2C_NORETURN void dart_throw_state(const char* msg) {
    dart_throw_kind(DART_EX_STATE, dstr_cstr(msg != NULL ? msg : ""));
}

int64_t d2c_mod_i64(int64_t a, int64_t b) {
    if (b == 0) dart_throw_kind(DART_EX_GENERIC, dstr_lit("IntegerDivisionByZeroException"));
    if (b == -1) return 0;
    int64_t r = a % b;
    if (r < 0) r += b < 0 ? -b : b;
    return r;
}

double d2c_mod_f64(double a, double b) {
    double r = fmod(a, b);
    if (r < 0) r += fabs(b);
    return r;
}

/* ── 装箱字符串 ── */

typedef struct DBoxStr {
    AnyGC base;
    string value;
} DBoxStr;

static void DBoxStr_gcMark(AnyGC* obj, int flag) {
    (void)obj;
    (void)flag;
}

static const ClassInfo DBoxStr_classInfo = {
    .typeId = 1, .typeName = "StringBox", .destroy = gc_destroy_free, .gcMark = DBoxStr_gcMark,
};

AnyGC* _box_str_impl(string s) {
    DBoxStr* b = (DBoxStr*)gc_alloc(sizeof(DBoxStr), &DBoxStr_classInfo);
    b->value = s;
    return (AnyGC*)b;
}

string dstr_unbox_impl(const void* p) {
    if (p == NULL) return dstr_cstr(NULL);
    return ((const DBoxStr*)p)->value;
}

/* ── List<string> ── */

void d2c_mark_dval(DVal v, int flag) {
    if (v.kind == 5 && v.as.obj != NULL) d2c_mark_child(v.as.obj, flag);
}

static void DArray_gcMark(AnyGC* obj, int flag) {
    DArray* arr = (DArray*)obj;
    for (int i = 0; i < arr->length; i++) d2c_mark_dval(arr->items[i], flag);
}

static int darray_items_inside(const DArray* arr) {
    return arr->items == (DVal*)(arr + 1);
}

static void DArray_destroy(AnyGC* obj) {
    DArray* arr = (DArray*)obj;
    if (arr->items != NULL && !darray_items_inside(arr)) d2c_free(arr->items);
    arr->items = NULL;
    arr->_storage = NULL;
}

static void DList_gcMark(AnyGC* obj, int flag) {
    DList* xs = (DList*)obj;
    if (xs->data != NULL) d2c_mark_child((AnyGC*)xs->data, flag);
}

static const ClassInfo DArray_classInfo = {
    .typeId = 2, .typeName = "Array", .destroy = DArray_destroy, .gcMark = DArray_gcMark,
};

static DArray* darray_new(int n) {
    int cap = n > 0 ? n : 4;
    size_t bytes = sizeof(DArray) + (size_t)cap * sizeof(DVal);
    DArray* arr = (DArray*)gc_alloc(bytes, &DArray_classInfo);
    arr->length = 0;
    arr->capacity = cap;
    arr->items = (DVal*)(arr + 1);
    arr->_storage = arr->items;
    arr->_data = arr;
    return arr;
}

static void darray_push(DArray* arr, DVal v) {
    if (arr->length == arr->capacity) {
        int cap = arr->capacity > 0 ? arr->capacity * 2 : 4;
        DVal* neu = (DVal*)d2c_xalloc((size_t)cap * sizeof(DVal));
        if (arr->length > 0) memcpy(neu, arr->items, (size_t)arr->length * sizeof(DVal));
        if (!darray_items_inside(arr)) d2c_free(arr->items);
        arr->items = neu;
        arr->_storage = neu;
        arr->capacity = cap;
    }
    arr->items[arr->length++] = v;
}

static bool d2c_is_record(const AnyGC* p);

static int dval_eq(DVal a, DVal b) {
    if (a.kind == 1 && b.kind == 2) return (double)a.as.i64 == b.as.f64;
    if (a.kind == 2 && b.kind == 1) return a.as.f64 == (double)b.as.i64;
    if (a.kind != b.kind) return 0;
    switch (a.kind) {
        case 1: return a.as.i64 == b.as.i64;
        case 2: return a.as.f64 == b.as.f64;
        case 3: return a.as.b == b.as.b;
        case 4:
            return dstr_eq_impl(a.as.str, b.as.str);
        case 5:
            if (a.as.obj == b.as.obj) return 1;
            return d2c_is_record(a.as.obj) && d2c_is_record(b.as.obj) && d2c_record_eq(a.as.obj, b.as.obj);
        default: return 1;
    }
}

DVal dval_null(void) { DVal v; memset(&v, 0, sizeof(v)); return v; }
DVal dval_i64(int64_t x) { DVal v = dval_null(); v.kind = 1; v.as.i64 = x; return v; }
DVal dval_f64(double x) { DVal v = dval_null(); v.kind = 2; v.as.f64 = x; return v; }
DVal dval_bool(bool x) { DVal v = dval_null(); v.kind = 3; v.as.b = x; return v; }
DVal dval_str_impl(string x) { DVal v = dval_null(); v.kind = 4; v.as.str = x; return v; }
DVal dval_obj(AnyGC* x) { DVal v = dval_null(); v.kind = 5; v.as.obj = x; return v; }

static AnyGC* box_val(DVal v);
static DVal unbox_val(AnyGC* p);

D2C_CONST ListClassInfo DList_info;
D2C_CONST SetClassInfo DSet_info;
D2C_CONST MapClassInfo DMap_info;
D2C_CONST ClassInfo DMapEntry_info;
D2C_CONST ClassInfo IntBox_info;
D2C_CONST ClassInfo BoxF64_info;
D2C_CONST ClassInfo BoxBool_info;
extern const ClassInfo StringBox_classInfo;

DList* dlist_new(void) {
    DList* xs = (DList*)gc_alloc(sizeof(DList), (const ClassInfo*)&DList_info);
    xs->data = darray_new(0);
    xs->_data = xs->data;
    return xs;
}

DList* dlist_of(int n, const DVal* items) {
    DList* xs = dlist_new();
    for (int i = 0; i < n; i++) darray_push(xs->data, items[i]);
    return xs;
}

DList* dlist_of_str(int n, const string* items) {
    DList* xs = dlist_new();
    for (int i = 0; i < n; i++) darray_push(xs->data, dval_str_impl(items[i]));
    return xs;
}

int dlist_length(const DList* xs) {
    if (xs == NULL || xs->data == NULL) return 0;
    return xs->data->length;
}

D2C_NORETURN static void d2c_index_error(int64_t i, int64_t n) {
    char buf[96];
    snprintf(buf, sizeof buf, "(index): Index out of range: index should be less than %d: %d", (int)n, (int)i);
    if (n == 0) snprintf(buf, sizeof buf, "(index): Index out of range: no indices are valid: %d", (int)i);
    dart_throw_kind(DART_EX_RANGE, dstr_cstr(buf));
}
D2C_NORETURN static void d2c_no_element(void) { dart_throw_kind(DART_EX_STATE, dstr_lit("No element")); }

static DVal dlist_at(const DList* xs, int i) {
    int n = xs == NULL || xs->data == NULL ? 0 : xs->data->length;
    if (i < 0 || i >= n) d2c_index_error(i, n);
    return xs->data->items[i];
}

string dlist_get_str(const DList* xs, int i) { return dlist_at(xs, i).as.str; }
int64_t dlist_at_i64(const DList* xs, int i) { return dlist_at(xs, i).as.i64; }
double dlist_at_f64(const DList* xs, int i) { return dlist_at(xs, i).as.f64; }
bool dlist_at_bool(const DList* xs, int i) { return dlist_at(xs, i).as.b; }
/* Object/dynamic 元素可能是标量，按需装箱，不能把 i64 当指针返回。 */
AnyGC* dlist_at_obj(const DList* xs, int i) { return dval_box(dlist_at(xs, i)); }

int dcoll_length(const AnyGC* obj) {
    if (obj == NULL || obj->classInfo == NULL) return 0;
    if (obj->classInfo->get_length) return (int)obj->classInfo->get_length((AnyGC*)obj);
    return 0;
}

int64_t list_at(DList* xs, int64_t i) { return dlist_at_i64(xs, (int)i); }

DList* list_filled(int64_t n, int64_t value) {
    DList* xs = dlist_new();
    for (int64_t i = 0; i < n; i++) darray_push(xs->data, dval_i64(value));
    return xs;
}

static void dlist_put_at(DList* xs, int64_t index, DVal value);
void list_put(DList* xs, int64_t index, int64_t value) { dlist_put_at(xs, index, dval_i64(value)); }

DVal dlist_at_val(const DList* xs, int i) {
    if (xs == NULL || xs->data == NULL || i < 0 || i >= xs->data->length) return dval_null();
    return xs->data->items[i];
}

static void dlist_put_at(DList* xs, int64_t index, DVal value) {
    int n = xs == NULL || xs->data == NULL ? 0 : xs->data->length;
    if (index < 0 || index >= n) d2c_index_error(index, n);
    xs->data->items[index] = value;
}

void dlist_put_f64(DList* xs, int64_t index, double value) { dlist_put_at(xs, index, dval_f64(value)); }
void dlist_put_bool(DList* xs, int64_t index, bool value) { dlist_put_at(xs, index, dval_bool(value)); }
void dlist_put_str(DList* xs, int64_t index, string value) { dlist_put_at(xs, index, dval_str_impl(value)); }
void dlist_put_obj(DList* xs, int64_t index, AnyGC* value) { dlist_put_at(xs, index, dval_obj(value)); }
void dlist_put_val(DList* xs, int64_t index, DVal value) { dlist_put_at(xs, index, value); }

DSet* dset_new(void) {
    DSet* s = (DSet*)gc_alloc(sizeof(DSet), (const ClassInfo*)&DSet_info);
    s->data = darray_new(0);
    s->_data = s->data;
    return s;
}

static uint32_t dval_hash(DVal v) {
    switch (v.kind) {
        case 1: return (uint32_t)v.as.i64 * 0x9E3779B1u;
        case 2: {
            if (v.as.f64 > -9.2e18 && v.as.f64 < 9.2e18 && v.as.f64 == (double)(int64_t)v.as.f64) return (uint32_t)(int64_t)v.as.f64 * 0x9E3779B1u;
            uint64_t u = 0;
            memcpy(&u, &v.as.f64, sizeof(u));
            return (uint32_t)(u ^ (u >> 32));
        }
        case 3: return v.as.b ? 3u : 2u;
        case 4: return (uint32_t)(uintptr_t)v.as.str.entry;
        case 5:
            if (d2c_is_record(v.as.obj)) {
                const TupleBox* t = (const TupleBox*)v.as.obj;
                uint32_t h = (uint32_t)t->count;
                for (int i = 0; i < t->count; i++) h = h * 31u + dval_hash(t->items[i]);
                return h;
            }
            return (uint32_t)(uintptr_t)v.as.obj * 0x9E3779B1u;
        default: return 0;
    }
}

static void dmap_rehash(DMap* m) {
    int n = m->keys != NULL ? m->keys->length : 0;
    int cap = 8;
    while (cap < n * 2) cap <<= 1;
    int* slots = (int*)d2c_xalloc((size_t)cap * sizeof(int));
    for (int i = 0; i < cap; i++) slots[i] = -1;
    int mask = cap - 1;
    for (int i = 0; i < n; i++) {
        int j = (int)(dval_hash(m->keys->items[i]) & (uint32_t)mask);
        while (slots[j] >= 0) j = (j + 1) & mask;
        slots[j] = i;
    }
    d2c_free(m->slots);
    m->slots = slots;
    m->slotCap = cap;
    m->slotLive = n;
}

static void dmap_index_new(DMap* m, int index) {
    if (m->slotCap == 0 || (m->slotLive + 1) * 10 > m->slotCap * 7) {
        dmap_rehash(m);
        return;
    }
    int mask = m->slotCap - 1;
    int j = (int)(dval_hash(m->keys->items[index]) & (uint32_t)mask);
    while (m->slots[j] >= 0) j = (j + 1) & mask;
    m->slots[j] = index;
    m->slotLive++;
}

DMap* dmap_new(void) {
    DMap* m = (DMap*)gc_alloc(sizeof(DMap), (const ClassInfo*)&DMap_info);
    m->keys = darray_new(0);
    m->values = darray_new(0);
    return m;
}

DMapEntry* dmap_entry(DVal key, DVal value) {
    DMapEntry* e = (DMapEntry*)gc_alloc(sizeof(DMapEntry), &DMapEntry_info);
    e->key = key;
    e->value = value;
    return e;
}

DMap* dmap_of(int n, AnyGC** entries) {
    DMap* m = dmap_new();
    for (int i = 0; i < n; i++) {
        DMapEntry* e = (DMapEntry*)entries[i];
        darray_push(m->keys, e->key);
        darray_push(m->values, e->value);
        dmap_index_new(m, m->keys->length - 1);
    }
    return m;
}

static int dmap_find(DMap* map, DVal key);

DMap* dmap_of_kv(int n, const DVal* kv) {
    DMap* m = dmap_new();
    for (int i = 0; i < n; i++) dmap_set_v(m, kv[2 * i], kv[2 * i + 1]);
    return m;
}

DSet* dset_of(int n, const DVal* items) {
    DSet* s = dset_new();
    for (int i = 0; i < n; i++) {
        bool dup = false;
        for (int j = 0; j < s->data->length && !dup; j++) dup = dval_eq(s->data->items[j], items[i]);
        if (!dup) darray_push(s->data, items[i]);
    }
    return s;
}

static int dmap_find(DMap* map, DVal key) {
    if (map == NULL || map->keys == NULL) return -1;
    if (map->slots == NULL) {
        for (int i = 0; i < map->keys->length; i++) {
            if (dval_eq(map->keys->items[i], key)) return i;
        }
        return -1;
    }
    int mask = map->slotCap - 1;
    int j = (int)(dval_hash(key) & (uint32_t)mask);
    for (int n = 0; n < map->slotCap; n++) {
        int idx = map->slots[j];
        if (idx < 0) return -1;
        if (idx < map->keys->length && dval_eq(map->keys->items[idx], key)) return idx;
        j = (j + 1) & mask;
    }
    return -1;
}

DVal dmap_get_v(DMap* map, DVal key) {
    int i = map == NULL ? -1 : dmap_find(map, key);
    return i < 0 ? dval_null() : map->values->items[i];
}
int64_t dmap_get_i64_v(DMap* map, DVal key) { return dval_as_i64(dmap_get_v(map, key)); }
double dmap_get_f64_v(DMap* map, DVal key) { return dval_as_f64(dmap_get_v(map, key)); }
bool dmap_get_bool_v(DMap* map, DVal key) { return dval_as_bool(dmap_get_v(map, key)); }
string dmap_get_str_v(DMap* map, DVal key) {
    DVal v = dmap_get_v(map, key);
    return v.kind == 0 ? dstr_null() : dval_as_str(v);
}
AnyGC* dmap_get_obj_v(DMap* map, DVal key) { return box_val(dmap_get_v(map, key)); }
bool dmap_missing_v(DMap* map, DVal key) { return map == NULL || dmap_find(map, key) < 0; }

static int64_t dmap_at_i64(DMap* map, string key) { return dmap_get_i64_v(map, dval_str_impl(key)); }
static bool dmap_at_is_null(DMap* map, string key) { return dmap_missing_v(map, dval_str_impl(key)); }

void dmap_put_val_impl(DMap* map, string key, DVal value) { dmap_set_v(map, dval_str_impl(key), value); }
void dmap_set_v(DMap* map, DVal k, DVal value) {
    int i = dmap_find(map, k);
    if (i < 0) {
        darray_push(map->keys, k);
        darray_push(map->values, value);
        dmap_index_new(map, map->keys->length - 1);
    } else {
        map->values->items[i] = value;
    }
}
void dmap_put_i64_impl(DMap* map, string key, int64_t value) { dmap_put_val_impl(map, key, dval_i64(value)); }

int64_t map_at(DMap* map, string key) { return dmap_at_i64(map, key); }
void map_put(DMap* map, string key, int64_t value) { dmap_put_i64_impl(map, key, value); }
bool map_at_is_null(DMap* map, string key) { return dmap_at_is_null(map, key); }

IntBox* int_box_new(int64_t v) {
    IntBox* b = (IntBox*)gc_alloc(sizeof(IntBox), &IntBox_info);
    b->value = v;
    return b;
}
DoubleBox* double_box_new(double v) {
    DoubleBox* b = (DoubleBox*)gc_alloc(sizeof(DoubleBox), &BoxF64_info);
    b->value = v;
    return b;
}
BoolBox* bool_box_new(bool v) {
    BoolBox* b = (BoolBox*)gc_alloc(sizeof(BoolBox), &BoxBool_info);
    b->value = v;
    return b;
}

typedef struct DBoxI64 { AnyGC base; int64_t value; } DBoxI64;
typedef struct DBoxF64 { AnyGC base; double value; } DBoxF64;
typedef struct DBoxBool { AnyGC base; bool value; } DBoxBool;

static const ClassInfo BoxI64_info = {.typeId = 4, .typeName = "int", .destroy = gc_destroy_free};
D2C_CONST ClassInfo BoxF64_info = {.typeId = 5, .typeName = "double", .destroy = gc_destroy_free};
D2C_CONST ClassInfo BoxBool_info = {.typeId = 6, .typeName = "bool", .destroy = gc_destroy_free};

AnyGC* _box_any_ptr(void* p) { return (AnyGC*)p; }

void dlist_push_val(DList* xs, DVal v) {
    if (xs == NULL || xs->data == NULL) return;
    darray_push(xs->data, v);
}

void dlist_clear(DList* xs) {
    if (xs != NULL && xs->data != NULL) xs->data->length = 0;
}

AnyGC* _box_i64_impl(int64_t v) {
    DBoxI64* b = (DBoxI64*)gc_alloc(sizeof(DBoxI64), &BoxI64_info);
    b->value = v;
    return (AnyGC*)b;
}
AnyGC* _box_f64_impl(double v) {
    DBoxF64* b = (DBoxF64*)gc_alloc(sizeof(DBoxF64), &BoxF64_info);
    b->value = v;
    return (AnyGC*)b;
}
AnyGC* _box_bool_impl(bool v) {
    DBoxBool* b = (DBoxBool*)gc_alloc(sizeof(DBoxBool), &BoxBool_info);
    b->value = v;
    return (AnyGC*)b;
}
D2C_NORETURN static void d2c_cast_error(const AnyGC* p, const char* want) {
    const char* have = p->classInfo && p->classInfo->typeName ? p->classInfo->typeName : "Object";
    DVal v = unbox_val((AnyGC*)p);
    if (v.kind == 4) have = "String";
    string parts[5] = {dstr_lit("type '"), dstr_cstr(have), dstr_lit("' is not a subtype of type '"),
                       dstr_cstr(want), dstr_lit("' in type cast")};
    dart_throw_kind(DART_EX_GENERIC, dstr_join(5, parts));
}
/* 盒子类型不符时不能按别的布局读字段；数值之间按 num 语义换算，其余抛 TypeError。 */
int64_t d2c_unbox_i64_impl(const void* p) {
    if (p == NULL) return D2C_NULL_I64;
    DVal v = unbox_val((AnyGC*)p);
    if (v.kind == 1) return v.as.i64;
    if (v.kind == 2) return (int64_t)v.as.f64;
    d2c_cast_error((const AnyGC*)p, "int");
}
double d2c_unbox_f64_impl(const void* p) {
    if (p == NULL) return d2c_null_f64();
    DVal v = unbox_val((AnyGC*)p);
    if (v.kind == 2) return v.as.f64;
    if (v.kind == 1) return (double)v.as.i64;
    d2c_cast_error((const AnyGC*)p, "double");
}
bool d2c_unbox_bool_impl(const void* p) {
    if (p == NULL) return false;
    DVal v = unbox_val((AnyGC*)p);
    if (v.kind == 3) return v.as.b;
    d2c_cast_error((const AnyGC*)p, "bool");
}
AnyGC* _box_bool_int(int v) { return _box_bool_impl(v != 0); }

static AnyGC* box_val(DVal v) {
    switch (v.kind) {
        case 1: return _box_i64_impl(v.as.i64);
        case 2: return _box_f64_impl(v.as.f64);
        case 3: return _box_bool_impl(v.as.b);
        case 4: return _box_str_impl(v.as.str);
        case 5: return v.as.obj;
        default: return NULL;
    }
}

static DVal unbox_val(AnyGC* p) {
    if (p == NULL || p->classInfo == NULL) return dval_null();
    const ClassInfo* ci = p->classInfo;
    if (ci == &IntBox_info || ci == &BoxI64_info) return dval_i64(((IntBox*)p)->value);
    if (ci == &BoxF64_info) return dval_f64(((DoubleBox*)p)->value);
    if (ci == &BoxBool_info) return dval_bool(((BoolBox*)p)->value);
    if (ci == &DBoxStr_classInfo || ci == &StringBox_classInfo) return dval_str_impl(((StringBox*)p)->value);
    return dval_obj(p);
}

typedef AnyGC* (*Fn1)(AnyGC*, AnyGC*);
typedef AnyGC* (*Fn2)(AnyGC*, AnyGC*, AnyGC*);

static AnyGC* call1(AnyGC* fn, AnyGC* arg) {
    DFn* f = (DFn*)fn;
    return ((Fn1)f->fnPtr)(fn, arg);
}
static AnyGC* call2(AnyGC* fn, AnyGC* a, AnyGC* b) {
    DFn* f = (DFn*)fn;
    return ((Fn2)f->fnPtr)(fn, a, b);
}

static int64_t list_len(AnyGC* self) { return dlist_length((DList*)self); }
static bool list_is_empty(AnyGC* self) { return dlist_length((DList*)self) == 0; }
static bool list_is_not_empty(AnyGC* self) { return !list_is_empty(self); }
static AnyGC* d2c_call0(AnyGC* fn);

/* 闭包回传的 bool 是装箱值；非 bool 时按 Dart 的类型错误前的宽松语义当真值。 */
static bool truthy(AnyGC* r) {
    DVal v = unbox_val(r);
    if (v.kind == 3) return v.as.b;
    if (v.kind == 1) return v.as.i64 != 0;
    return v.kind != 0;
}
static int arg_int(AnyGC* p, int dflt) {
    if (p == NULL) return dflt;
    DVal v = unbox_val(p);
    return v.kind == 1 ? (int)v.as.i64 : v.kind == 2 ? (int)v.as.f64 : dflt;
}
/* List / Set 的元素数组；其它可迭代对象（Map 的 keys 等）都先物化成 List。 */
D2C_CONST ListClassInfo DIterable_info;
/* where/map/take 等在 Dart 里返回惰性 Iterable：这里仍物化成 DList，只换 ClassInfo，
   让 toString 打印 (a, b)，`is List` 为 false。 */
static AnyGC* as_iterable(AnyGC* xs) {
    if (xs != NULL) xs->classInfo = (const ClassInfo*)&DIterable_info;
    return xs;
}
static DArray* iter_items(AnyGC* p) {
    if (p == NULL || p->classInfo == NULL) return NULL;
    if (p->classInfo == (const ClassInfo*)&DList_info) return ((DList*)p)->data;
    if (p->classInfo == (const ClassInfo*)&DIterable_info) return ((DList*)p)->data;
    if (p->classInfo == (const ClassInfo*)&DSet_info) return ((DSet*)p)->data;
    return NULL;
}
static void range_check(int start, int end, int n) {
    if (start < 0 || start > n) d2c_index_error(start, n + 1);
    if (end < start || end > n) d2c_index_error(end, n + 1);
}
static DList* list_slice(DList* xs, int start, int end) {
    DList* out = dlist_new();
    for (int i = start; i < end; i++) darray_push(out->data, xs->data->items[i]);
    return out;
}
static void list_erase(DList* xs, int start, int end) {
    DArray* a = xs->data;
    int k = end - start;
    if (k <= 0) return;
    memmove(a->items + start, a->items + end, (size_t)(a->length - end) * sizeof(DVal));
    a->length -= k;
}

static AnyGC* list_first(AnyGC* self) {
    DList* xs = (DList*)self;
    if (dlist_length(xs) == 0) d2c_no_element();
    return box_val(xs->data->items[0]);
}
static AnyGC* list_last(AnyGC* self) {
    DList* xs = (DList*)self;
    if (dlist_length(xs) == 0) d2c_no_element();
    return box_val(xs->data->items[xs->data->length - 1]);
}
static AnyGC* list_single(AnyGC* self) {
    DList* xs = (DList*)self;
    if (dlist_length(xs) == 0) d2c_no_element();
    if (dlist_length(xs) > 1) dart_throw_kind(DART_EX_STATE, dstr_lit("Too many elements"));
    return box_val(xs->data->items[0]);
}
static void list_add(AnyGC* self, AnyGC* v) {
    darray_push(((DList*)self)->data, unbox_val(v));
}
static AnyGC* list_remove_at(AnyGC* self, AnyGC* index) {
    DList* xs = (DList*)self;
    int i = arg_int(index, -1);
    DVal old = dlist_at(xs, i);
    list_erase(xs, i, i + 1);
    return box_val(old);
}
static AnyGC* list_remove_last(AnyGC* self) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs);
    if (n == 0) d2c_index_error(-1, 0);
    DVal old = xs->data->items[n - 1];
    xs->data->length--;
    return box_val(old);
}
static bool list_remove(AnyGC* self, AnyGC* v) {
    DList* xs = (DList*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < xs->data->length; i++) {
        if (!dval_eq(xs->data->items[i], want)) continue;
        list_erase(xs, i, i + 1);
        return true;
    }
    return false;
}
static bool list_contains(AnyGC* self, AnyGC* v) {
    DVal want = unbox_val(v);
    DList* xs = (DList*)self;
    for (int i = 0; i < xs->data->length; i++) if (dval_eq(xs->data->items[i], want)) return true;
    return false;
}
static int64_t list_index_of(AnyGC* self, AnyGC* v, AnyGC* start) {
    DVal want = unbox_val(v);
    DList* xs = (DList*)self;
    int i = arg_int(start, 0);
    if (i < 0) i = 0;
    for (; i < xs->data->length; i++) if (dval_eq(xs->data->items[i], want)) return i;
    return -1;
}
static int64_t list_index_where(AnyGC* self, AnyGC* pred, AnyGC* start) {
    DList* xs = (DList*)self;
    int i = arg_int(start, 0);
    if (i < 0) i = 0;
    for (; i < xs->data->length; i++) if (truthy(call1(pred, box_val(xs->data->items[i])))) return i;
    return -1;
}
static int64_t list_last_index_where(AnyGC* self, AnyGC* pred, AnyGC* start) {
    DList* xs = (DList*)self;
    int i = arg_int(start, xs->data->length - 1);
    if (i >= xs->data->length) i = xs->data->length - 1;
    for (; i >= 0; i--) if (truthy(call1(pred, box_val(xs->data->items[i])))) return i;
    return -1;
}
static AnyGC* list_where(AnyGC* self, AnyGC* pred) {
    DList* xs = (DList*)self;
    DList* out = dlist_new();
    for (int i = 0; i < xs->data->length; i++) {
        if (truthy(call1(pred, box_val(xs->data->items[i])))) darray_push(out->data, xs->data->items[i]);
    }
    return as_iterable((AnyGC*)out);
}
static void list_filter_in_place(DList* xs, AnyGC* pred, bool keep_matches) {
    DArray* a = xs->data;
    int w = 0;
    for (int i = 0; i < a->length; i++) {
        DVal v = a->items[i];
        if (truthy(call1(pred, box_val(v))) == keep_matches) a->items[w++] = v;
    }
    a->length = w;
}
static void list_remove_where(AnyGC* self, AnyGC* pred) { list_filter_in_place((DList*)self, pred, false); }
static void list_retain_where(AnyGC* self, AnyGC* pred) { list_filter_in_place((DList*)self, pred, true); }
static bool list_any(AnyGC* self, AnyGC* pred) {
    DArray* a = iter_items(self);
    for (int i = 0; a != NULL && i < a->length; i++) if (truthy(call1(pred, box_val(a->items[i])))) return true;
    return false;
}
static bool list_every(AnyGC* self, AnyGC* pred) {
    DArray* a = iter_items(self);
    for (int i = 0; a != NULL && i < a->length; i++) if (!truthy(call1(pred, box_val(a->items[i])))) return false;
    return true;
}
static AnyGC* list_find(AnyGC* self, AnyGC* pred, AnyGC* or_else, int mode) {
    /* mode 0 firstWhere, 1 lastWhere, 2 singleWhere */
    DArray* a = iter_items(self);
    int n = a == NULL ? 0 : a->length;
    int hit = -1;
    for (int k = 0; k < n; k++) {
        int i = mode == 1 ? n - 1 - k : k;
        if (!truthy(call1(pred, box_val(a->items[i])))) continue;
        if (mode != 2) return box_val(a->items[i]);
        if (hit >= 0) dart_throw_kind(DART_EX_STATE, dstr_lit("Too many elements"));
        hit = i;
    }
    if (hit >= 0) return box_val(a->items[hit]);
    if (or_else != NULL) return d2c_call0(or_else);
    d2c_no_element();
}
static AnyGC* list_first_where(AnyGC* s, AnyGC* p, AnyGC* e) { return list_find(s, p, e, 0); }
static AnyGC* list_last_where(AnyGC* s, AnyGC* p, AnyGC* e) { return list_find(s, p, e, 1); }
static AnyGC* list_single_where(AnyGC* s, AnyGC* p, AnyGC* e) { return list_find(s, p, e, 2); }
static AnyGC* list_take_while(AnyGC* self, AnyGC* pred) {
    DList* xs = (DList*)self;
    int i = 0;
    while (i < xs->data->length && truthy(call1(pred, box_val(xs->data->items[i])))) i++;
    return as_iterable((AnyGC*)list_slice(xs, 0, i));
}
static AnyGC* list_skip_while(AnyGC* self, AnyGC* pred) {
    DList* xs = (DList*)self;
    int i = 0;
    while (i < xs->data->length && truthy(call1(pred, box_val(xs->data->items[i])))) i++;
    return as_iterable((AnyGC*)list_slice(xs, i, xs->data->length));
}
static AnyGC* list_to_set(AnyGC* self);
static AnyGC* list_plus(AnyGC* self, AnyGC* other) {
    DList* out = list_slice((DList*)self, 0, dlist_length((DList*)self));
    DArray* b = iter_items(other);
    for (int i = 0; b != NULL && i < b->length; i++) darray_push(out->data, b->items[i]);
    return (AnyGC*)out;
}
static AnyGC* list_followed_by(AnyGC* self, AnyGC* other) { return as_iterable(list_plus(self, other)); }
static void list_clear(AnyGC* self) { ((DList*)self)->data->length = 0; }
static AnyGC* list_element_at(AnyGC* self, AnyGC* index) {
    return box_val(dlist_at((DList*)self, arg_int(index, -1)));
}
static AnyGC* list_join(AnyGC* self, AnyGC* sep) {
    DArray* a = iter_items(self);
    int n = a == NULL ? 0 : a->length;
    if (n == 0) return _box_str_impl(dstr_lit(""));
    string s = sep == NULL ? dstr_lit("") : dval_as_str(unbox_val(sep));
    string* parts = (string*)d2c_xalloc(sizeof(string) * (size_t)(2 * n));
    int k = 0;
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = s;
        parts[k++] = dval_as_str(a->items[i]);
    }
    string out = dstr_join(k, parts);
    d2c_free(parts);
    return _box_str_impl(out);
}
static AnyGC* list_sublist(AnyGC* self, AnyGC* start, AnyGC* end) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs);
    int a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    return (AnyGC*)list_slice(xs, a, b);
}
static AnyGC* list_get_range(AnyGC* self, AnyGC* start, AnyGC* end) {
    return as_iterable(list_sublist(self, start, end));
}
static AnyGC* list_take(AnyGC* self, AnyGC* count) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs), k = arg_int(count, 0);
    return as_iterable((AnyGC*)list_slice(xs, 0, k < 0 ? 0 : k > n ? n : k));
}
static AnyGC* list_skip(AnyGC* self, AnyGC* count) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs), k = arg_int(count, 0);
    return as_iterable((AnyGC*)list_slice(xs, k < 0 ? 0 : k > n ? n : k, n));
}
static void list_insert(AnyGC* self, AnyGC* index, AnyGC* v) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs), i = arg_int(index, -1);
    if (i < 0 || i > n) d2c_index_error(i, n + 1);
    darray_push(xs->data, dval_null());
    DArray* a = xs->data;
    memmove(a->items + i + 1, a->items + i, (size_t)(n - i) * sizeof(DVal));
    a->items[i] = unbox_val(v);
}
static void list_add_all(AnyGC* self, AnyGC* other) {
    DList* xs = (DList*)self;
    DArray* b = iter_items(other);
    if (b == NULL) return;
    int n = b->length;
    for (int i = 0; i < n; i++) darray_push(xs->data, b->items[i]);
}
static int64_t list_cmp(AnyGC* cmp, DVal a, DVal b) {
    if (cmp == NULL) return d2c_compare_dval(a, b);
    return dval_as_i64(unbox_val(call2(cmp, box_val(a), box_val(b))));
}
/* 归并排序：稳定、O(n log n)、比较次数确定，嵌入式上不依赖 qsort。 */
static void list_sort(AnyGC* self, AnyGC* cmp) {
    DArray* a = ((DList*)self)->data;
    int n = a->length;
    if (n < 2) return;
    DVal* tmp = (DVal*)d2c_xalloc(sizeof(DVal) * (size_t)n);
    for (int width = 1; width < n; width *= 2) {
        for (int lo = 0; lo < n - width; lo += 2 * width) {
            int mid = lo + width, hi = lo + 2 * width < n ? lo + 2 * width : n;
            int i = lo, j = mid, k = lo;
            while (i < mid && j < hi) tmp[k++] = list_cmp(cmp, a->items[j], a->items[i]) < 0 ? a->items[j++] : a->items[i++];
            while (i < mid) tmp[k++] = a->items[i++];
            while (j < hi) tmp[k++] = a->items[j++];
            memcpy(a->items + lo, tmp + lo, sizeof(DVal) * (size_t)(hi - lo));
        }
    }
    d2c_free(tmp);
}
static AnyGC* list_fold(AnyGC* self, AnyGC* init, AnyGC* fn) {
    DArray* a = iter_items(self);
    AnyGC* acc = init;
    for (int i = 0; a != NULL && i < a->length; i++) acc = call2(fn, acc, box_val(a->items[i]));
    return acc;
}
static AnyGC* list_expand(AnyGC* self, AnyGC* fn) {
    DArray* a = iter_items(self);
    DList* out = dlist_new();
    for (int i = 0; a != NULL && i < a->length; i++) {
        DArray* part = iter_items(call1(fn, box_val(a->items[i])));
        for (int j = 0; part != NULL && j < part->length; j++) darray_push(out->data, part->items[j]);
    }
    return as_iterable((AnyGC*)out);
}
static AnyGC* list_identity(AnyGC* self) { return self; }
static AnyGC* list_as_map(AnyGC* self) {
    DList* xs = (DList*)self;
    DMap* m = dmap_new();
    for (int i = 0; i < dlist_length(xs); i++) dmap_set_v(m, dval_i64(i), xs->data->items[i]);
    return (AnyGC*)m;
}
static AnyGC* list_reversed(AnyGC* self) {
    DList* xs = (DList*)self;
    DList* out = dlist_new();
    for (int i = dlist_length(xs) - 1; i >= 0; i--) darray_push(out->data, xs->data->items[i]);
    return as_iterable((AnyGC*)out);
}
static void list_remove_range(AnyGC* self, AnyGC* start, AnyGC* end) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs), a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    list_erase(xs, a, b);
}
static void list_fill_range(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* fill) {
    DList* xs = (DList*)self;
    int n = dlist_length(xs), a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    DVal v = unbox_val(fill);
    for (int i = a; i < b; i++) xs->data->items[i] = v;
}
static AnyGC* list_map(AnyGC* self, AnyGC* fn) {
    DList* xs = (DList*)self;
    DList* out = dlist_new();
    for (int i = 0; i < xs->data->length; i++) {
        darray_push(out->data, unbox_val(call1(fn, box_val(xs->data->items[i]))));
    }
    return as_iterable((AnyGC*)out);
}
static AnyGC* list_reduce(AnyGC* self, AnyGC* fn) {
    DList* xs = (DList*)self;
    if (dlist_length(xs) == 0) d2c_no_element();
    DVal acc = xs->data->items[0];
    for (int i = 1; i < xs->data->length; i++) {
        acc = unbox_val(call2(fn, box_val(acc), box_val(xs->data->items[i])));
    }
    return box_val(acc);
}
AnyGC* d2c_list_copy(AnyGC* self) {
    DArray* a = iter_items(self);
    DList* out = dlist_new();
    for (int i = 0; a != NULL && i < a->length; i++) darray_push(out->data, a->items[i]);
    return (AnyGC*)out;
}
static AnyGC* list_to_list(AnyGC* self) { return d2c_list_copy(self); }
static string list_to_string(AnyGC* self) {
    DList* xs = (DList*)self;
    int n = xs->data->length;
    if (n == 0) return dstr_lit("[]");
    string* parts = (string*)d2c_malloc(sizeof(string) * (size_t)(2 * n + 1));
    int k = 0;
    parts[k++] = dstr_lit("[");
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = dstr_lit(", ");
        parts[k++] = dval_as_str(xs->data->items[i]);
    }
    parts[k++] = dstr_lit("]");
    string out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}
static void list_foreach(AnyGC* self, AnyGC* fn) {
    DList* xs = (DList*)self;
    for (int i = 0; i < xs->data->length; i++) call1(fn, box_val(xs->data->items[i]));
}

typedef struct DIter {
    AnyGC base;
    DList* xs;
    int index;
} DIter;
static void DIter_gcMark(AnyGC* obj, int flag) {
    DIter* it = (DIter*)obj;
    if (it->xs != NULL) d2c_mark_child(it->xs, flag);
}
static const ClassInfo DIter_info = { .typeName = "Iterator", .destroy = gc_destroy_free, .gcMark = DIter_gcMark };

/* Set 的迭代器复用 List 的：先把元素拷进一个新 List。 */
static AnyGC* list_get_iterator(AnyGC* self) {
    DIter* it = (DIter*)gc_alloc(sizeof(DIter), &DIter_info);
    DArray* a = iter_items(self);
    if (self->classInfo == (const ClassInfo*)&DList_info ||
        self->classInfo == (const ClassInfo*)&DIterable_info) {
        it->xs = (DList*)self;
    } else {
        D2C_PIN(it);
        DList* copy = dlist_new();
        for (int i = 0; a != NULL && i < a->length; i++) darray_push(copy->data, a->items[i]);
        it->xs = copy;
    }
    it->index = -1;
    return (AnyGC*)it;
}

static string join_bracketed(const char* open, const char* close, DArray* a, DArray* kv);
static string iterable_to_string(AnyGC* self) {
    return join_bracketed("(", ")", ((DList*)self)->data, NULL);
}

#define D2C_LIST_SLOTS(to_string) \
    .destroy = gc_destroy_free, .gcMark = DList_gcMark, \
    .get_length = list_len, .get_isEmpty = list_is_empty, .get_isNotEmpty = list_is_not_empty, \
    .toString = to_string, .contains = list_contains, .get_iterator = list_get_iterator, \
    .get_first = list_first, .get_last = list_last, .add = list_add, \
    .removeAt = list_remove_at, .remove = list_remove, .indexOf = list_index_of, .forEach = list_foreach, \
    .where = list_where, .map = list_map, .reduce = list_reduce, .toList = list_to_list, \
    .toSet = list_to_set, .plus = list_plus, .clear = list_clear, .elementAt = list_element_at, \
    .join = list_join, .sublist = list_sublist, .getRange = list_get_range, .take = list_take, \
    .skip = list_skip, .any_ = list_any, .every_ = list_every, .insert = list_insert, \
    .addAll = list_add_all, .sort = list_sort, .fold = list_fold, .expand = list_expand, \
    .cast_ = list_identity, .whereType = list_identity, .followedBy = list_followed_by, .asMap = list_as_map, \
    .get_reversed = list_reversed, .get_single = list_single, .removeLast = list_remove_last, \
    .removeWhere = list_remove_where, .retainWhere = list_retain_where, \
    .removeRange = list_remove_range, .fillRange = list_fill_range, \
    .indexWhere = list_index_where, .lastIndexWhere = list_last_index_where, \
    .firstWhere = list_first_where, .lastWhere = list_last_where, .singleWhere = list_single_where, \
    .takeWhile = list_take_while, .skipWhile = list_skip_while

D2C_CONST ListClassInfo DIterable_info = {
    .typeId = 3, .typeName = "Iterable", D2C_LIST_SLOTS(iterable_to_string),
};

D2C_CONST ListClassInfo DList_info = {
    .typeId = 3, .typeName = "List", D2C_LIST_SLOTS(list_to_string),
};

static int64_t set_len(AnyGC* self) {
    DSet* s = (DSet*)self;
    return s->data ? s->data->length : 0;
}
static bool set_empty(AnyGC* self) { return set_len(self) == 0; }
static bool set_not_empty(AnyGC* self) { return !set_empty(self); }
static bool set_contains(AnyGC* self, AnyGC* v) {
    DVal want = unbox_val(v);
    DSet* s = (DSet*)self;
    for (int i = 0; i < s->data->length; i++) if (dval_eq(s->data->items[i], want)) return true;
    return false;
}
static bool set_add(AnyGC* self, AnyGC* v) {
    if (set_contains(self, v)) return false;
    darray_push(((DSet*)self)->data, unbox_val(v));
    return true;
}
static bool set_remove(AnyGC* self, AnyGC* v) {
    DSet* s = (DSet*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < s->data->length; i++) {
        if (!dval_eq(s->data->items[i], want)) continue;
        for (int j = i; j < s->data->length - 1; j++) s->data->items[j] = s->data->items[j + 1];
        s->data->length--;
        return true;
    }
    return false;
}
static AnyGC* set_combine(AnyGC* a, AnyGC* b, int mode) {
    /* 0 union, 1 intersection, 2 difference */
    DSet* out = dset_new();
    DSet* sa = (DSet*)a;
    DSet* sb = (DSet*)b;
    if (mode == 0 || mode == 2) {
        for (int i = 0; i < sa->data->length; i++) {
            int in_b = 0;
            for (int j = 0; j < sb->data->length; j++)
                if (dval_eq(sa->data->items[i], sb->data->items[j])) in_b = 1;
            if (mode == 0 || !in_b) darray_push(out->data, sa->data->items[i]);
        }
    }
    if (mode == 0) {
        for (int j = 0; j < sb->data->length; j++) {
            int seen = 0;
            for (int i = 0; i < out->data->length; i++)
                if (dval_eq(out->data->items[i], sb->data->items[j])) seen = 1;
            if (!seen) darray_push(out->data, sb->data->items[j]);
        }
    }
    if (mode == 1) {
        for (int i = 0; i < sa->data->length; i++) {
            for (int j = 0; j < sb->data->length; j++) {
                if (dval_eq(sa->data->items[i], sb->data->items[j])) {
                    darray_push(out->data, sa->data->items[i]);
                    break;
                }
            }
        }
    }
    return (AnyGC*)out;
}
static AnyGC* set_union(AnyGC* a, AnyGC* b) { return set_combine(a, b, 0); }
static AnyGC* set_inter(AnyGC* a, AnyGC* b) { return set_combine(a, b, 1); }
static AnyGC* set_diff(AnyGC* a, AnyGC* b) { return set_combine(a, b, 2); }
static void set_foreach(AnyGC* self, AnyGC* fn) {
    DSet* s = (DSet*)self;
    for (int i = 0; i < s->data->length; i++) call1(fn, box_val(s->data->items[i]));
}
/* 拼接 "<open>a, b<close>"；kv 非空时按 "k: v" 成对输出。 */
static string join_bracketed(const char* open, const char* close, DArray* a, DArray* kv) {
    int n = a == NULL ? 0 : a->length;
    int per = kv != NULL ? 4 : 2;
    string* parts = (string*)d2c_xalloc(sizeof(string) * (size_t)(per * n + 2));
    string comma = dstr_lit(", "), colon = dstr_lit(": ");
    int k = 0;
    parts[k++] = dstr_lit(open);
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = comma;
        parts[k++] = dval_as_str(a->items[i]);
        if (kv != NULL) {
            parts[k++] = colon;
            parts[k++] = dval_as_str(kv->items[i]);
        }
    }
    parts[k++] = dstr_lit(close);
    string out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}

static void DSet_gcMark(AnyGC* obj, int flag) {
    DSet* s = (DSet*)obj;
    if (s->data != NULL) d2c_mark_child((AnyGC*)s->data, flag);
}
static string set_to_string(AnyGC* self) { return join_bracketed("{", "}", ((DSet*)self)->data, NULL); }
static AnyGC* set_first(AnyGC* self) {
    DSet* s = (DSet*)self;
    if (s->data->length == 0) d2c_no_element();
    return box_val(s->data->items[0]);
}
static AnyGC* set_last(AnyGC* self) {
    DSet* s = (DSet*)self;
    if (s->data->length == 0) d2c_no_element();
    return box_val(s->data->items[s->data->length - 1]);
}
static AnyGC* set_single(AnyGC* self) {
    DSet* s = (DSet*)self;
    if (s->data->length == 0) d2c_no_element();
    if (s->data->length > 1) dart_throw_kind(DART_EX_STATE, dstr_lit("Too many elements"));
    return box_val(s->data->items[0]);
}
static void set_add_all(AnyGC* self, AnyGC* other) {
    DArray* b = iter_items(other);
    if (b == NULL) return;
    int n = b->length;
    for (int i = 0; i < n; i++) set_add(self, box_val(b->items[i]));
}
static bool set_contains_all(AnyGC* self, AnyGC* other) {
    DArray* b = iter_items(other);
    for (int i = 0; b != NULL && i < b->length; i++) if (!set_contains(self, box_val(b->items[i]))) return false;
    return true;
}
static void set_clear(AnyGC* self) { ((DSet*)self)->data->length = 0; }
static AnyGC* set_where(AnyGC* self, AnyGC* pred) {
    DSet* s = (DSet*)self;
    DList* out = dlist_new();
    for (int i = 0; i < s->data->length; i++)
        if (truthy(call1(pred, box_val(s->data->items[i])))) darray_push(out->data, s->data->items[i]);
    return as_iterable((AnyGC*)out);
}
static AnyGC* set_to_list(AnyGC* self) {
    DSet* s = (DSet*)self;
    DList* out = dlist_new();
    for (int i = 0; i < s->data->length; i++) darray_push(out->data, s->data->items[i]);
    return (AnyGC*)out;
}
static AnyGC* set_lookup(AnyGC* self, AnyGC* v) {
    DSet* s = (DSet*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < s->data->length; i++) if (dval_eq(s->data->items[i], want)) return box_val(s->data->items[i]);
    return NULL;
}
static void set_filter_in_place(AnyGC* self, AnyGC* pred, bool keep_matches) {
    DArray* a = ((DSet*)self)->data;
    int w = 0;
    for (int i = 0; i < a->length; i++) {
        DVal v = a->items[i];
        if (truthy(call1(pred, box_val(v))) == keep_matches) a->items[w++] = v;
    }
    a->length = w;
}
static void set_remove_where(AnyGC* self, AnyGC* pred) { set_filter_in_place(self, pred, false); }
static void set_retain_where(AnyGC* self, AnyGC* pred) { set_filter_in_place(self, pred, true); }

static AnyGC* list_to_set(AnyGC* self) {
    DSet* out = dset_new();
    D2C_PIN(out);
    DArray* a = ((DList*)self)->data;
    for (int i = 0; i < a->length; i++) set_add((AnyGC*)out, box_val(a->items[i]));
    return (AnyGC*)out;
}

D2C_CONST SetClassInfo DSet_info = {
    .typeId = 7, .typeName = "Set", .destroy = gc_destroy_free, .gcMark = DSet_gcMark,
    .get_length = set_len, .get_isEmpty = set_empty, .get_isNotEmpty = set_not_empty,
    .toString = set_to_string, .contains = set_contains, .get_iterator = list_get_iterator,
    .get_first = set_first, .get_last = set_last, .get_single = set_single,
    .add = set_add, .addAll = set_add_all, .remove = set_remove, .containsAll = set_contains_all,
    .clear = set_clear, .forEach = set_foreach, .where = set_where,
    .unionSet = set_union, .intersection = set_inter, .difference = set_diff,
    .toList = set_to_list, .lookup = set_lookup, .removeWhere = set_remove_where,
    .retainWhere = set_retain_where, .any_ = list_any, .every_ = list_every,
};

static int64_t map_len(AnyGC* self) { return ((DMap*)self)->keys->length; }
static bool map_empty(AnyGC* self) { return map_len(self) == 0; }
static bool map_not_empty(AnyGC* self) { return !map_empty(self); }
static bool map_contains_key(AnyGC* self, AnyGC* key) {
    return dmap_find((DMap*)self, unbox_val(key)) >= 0;
}
static bool map_contains_value(AnyGC* self, AnyGC* v) {
    DMap* m = (DMap*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < m->values->length; i++) if (dval_eq(m->values->items[i], want)) return true;
    return false;
}
static AnyGC* map_remove(AnyGC* self, AnyGC* key) {
    DMap* m = (DMap*)self;
    int i = dmap_find(m, unbox_val(key));
    if (i < 0) return NULL;
    DVal old = m->values->items[i];
    for (int j = i; j < m->keys->length - 1; j++) {
        m->keys->items[j] = m->keys->items[j + 1];
        m->values->items[j] = m->values->items[j + 1];
    }
    m->keys->length--;
    m->values->length--;
    dmap_rehash(m);
    return box_val(old);
}
static AnyGC* map_keys(AnyGC* self) {
    DMap* m = (DMap*)self;
    DList* xs = dlist_new();
    for (int i = 0; i < m->keys->length; i++) darray_push(xs->data, m->keys->items[i]);
    return as_iterable((AnyGC*)xs);
}
static AnyGC* map_values(AnyGC* self) {
    DMap* m = (DMap*)self;
    DList* xs = dlist_new();
    for (int i = 0; i < m->values->length; i++) darray_push(xs->data, m->values->items[i]);
    return as_iterable((AnyGC*)xs);
}
static void map_foreach(AnyGC* self, AnyGC* fn) {
    DMap* m = (DMap*)self;
    for (int i = 0; i < m->keys->length; i++)
        call2(fn, box_val(m->keys->items[i]), box_val(m->values->items[i]));
}
static string map_to_string(AnyGC* self) {
    DMap* m = (DMap*)self;
    return join_bracketed("{", "}", m->keys, m->values);
}
static void map_clear(AnyGC* self) {
    DMap* m = (DMap*)self;
    m->keys->length = 0;
    m->values->length = 0;
    d2c_free(m->slots);
    m->slots = NULL;
    m->slotCap = 0;
    m->slotLive = 0;
}
static void map_add_all(AnyGC* self, AnyGC* other) {
    if (other == NULL || other->classInfo != (const ClassInfo*)&DMap_info) return;
    DMap* src = (DMap*)other;
    int n = src->keys->length;
    for (int i = 0; i < n; i++) dmap_set_v((DMap*)self, src->keys->items[i], src->values->items[i]);
}
static AnyGC* map_put_if_absent(AnyGC* self, AnyGC* key, AnyGC* if_absent) {
    DMap* m = (DMap*)self;
    DVal k = unbox_val(key);
    int i = dmap_find(m, k);
    if (i >= 0) return box_val(m->values->items[i]);
    AnyGC* v = d2c_call0(if_absent);
    dmap_set_v(m, k, unbox_val(v));
    return v;
}
static AnyGC* map_entries(AnyGC* self) {
    DMap* m = (DMap*)self;
    DList* out = dlist_new();
    D2C_PIN(out);
    for (int i = 0; i < m->keys->length; i++)
        darray_push(out->data, dval_obj((AnyGC*)dmap_entry(m->keys->items[i], m->values->items[i])));
    return (AnyGC*)out;
}
static AnyGC* map_map(AnyGC* self, AnyGC* fn) {
    DMap* m = (DMap*)self;
    DMap* out = dmap_new();
    D2C_PIN(out);
    for (int i = 0; i < m->keys->length; i++) {
        AnyGC* r = call2(fn, box_val(m->keys->items[i]), box_val(m->values->items[i]));
        if (r == NULL || r->classInfo != &DMapEntry_info) continue;
        dmap_set_v(out, ((DMapEntry*)r)->key, ((DMapEntry*)r)->value);
    }
    return (AnyGC*)out;
}

static void DMap_gcMark(AnyGC* obj, int flag) {
    DMap* m = (DMap*)obj;
    if (m->keys != NULL) d2c_mark_child((AnyGC*)m->keys, flag);
    if (m->values != NULL) d2c_mark_child((AnyGC*)m->values, flag);
}
static void DMap_destroy(AnyGC* obj) {
    DMap* m = (DMap*)obj;
    d2c_free(m->slots);
    m->slots = NULL;
    m->slotCap = 0;
    m->slotLive = 0;
}

D2C_CONST MapClassInfo DMap_info = {
    .typeId = 8, .typeName = "Map", .destroy = DMap_destroy, .gcMark = DMap_gcMark,
    .get_length = map_len, .get_isEmpty = map_empty, .get_isNotEmpty = map_not_empty,
    .toString = map_to_string,
    .containsKey = map_contains_key, .containsValue = map_contains_value, .remove = map_remove,
    .forEach = map_foreach, .get_keys = map_keys, .get_values = map_values,
    .clear = map_clear, .addAll = map_add_all, .putIfAbsent = map_put_if_absent,
    .get_entries = map_entries, .map = map_map,
};

static void DMapEntry_gcMark(AnyGC* obj, int flag) {
    DMapEntry* e = (DMapEntry*)obj;
    d2c_mark_dval(e->key, flag);
    d2c_mark_dval(e->value, flag);
}
static string DMapEntry_toString(AnyGC* obj) {
    DMapEntry* e = (DMapEntry*)obj;
    string parts[5] = {dstr_lit("MapEntry("), dval_as_str(e->key), dstr_lit(": "), dval_as_str(e->value), dstr_lit(")")};
    return dstr_join(5, parts);
}
D2C_CONST ClassInfo DMapEntry_info = {
    .typeId = 9, .typeName = "MapEntry", .destroy = gc_destroy_free, .gcMark = DMapEntry_gcMark,
    .toString = DMapEntry_toString,
};
D2C_CONST ClassInfo IntBox_info = {.typeId = 10, .typeName = "IntBox", .destroy = gc_destroy_free};

int g_ex_kind = DART_EX_NONE;
string g_ex_msg;
DExFrame* g_ex_frame = NULL;

string d2c_ex_text(void) {
    static const char* const prefix[] = {
        "", "Bad state: ", "Invalid argument(s): ", "RangeError: ", "FormatException: ", "",
    };
    int k = g_ex_kind;
    if (k < 0 || k > DART_EX_GENERIC || prefix[k][0] == '\0') return g_ex_msg;
    return dstr_concat2_impl(dstr_lit(prefix[k]), g_ex_msg);
}

D2C_NORETURN void dart_throw_kind(int kind, string msg) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = NULL;
    dart_rethrow();
}

D2C_NORETURN void dart_throw_obj(AnyGC* obj) {
    string text = d2c_obj_to_string(obj);
    g_ex_kind = DART_EX_GENERIC;
    g_ex_msg = text;
    g_ex_obj = obj;
    dart_rethrow();
}

AnyGC* d2c_ex_object(void) { return g_ex_obj; }

static string d2c_ex_text_of(int kind, string msg) {
    int saved_kind = g_ex_kind;
    string saved_msg = g_ex_msg;
    g_ex_kind = kind;
    g_ex_msg = msg;
    string text = d2c_ex_text();
    g_ex_kind = saved_kind;
    g_ex_msg = saved_msg;
    return text;
}

static string DartExceptionBox_toString(AnyGC* obj) {
    DartExceptionBox* b = (DartExceptionBox*)obj;
    return d2c_ex_text_of(b->value.kind, b->value.message);
}

static const ClassInfo DartExceptionBox_info = {
    .typeName = "Exception", .destroy = gc_destroy_free, .toString = DartExceptionBox_toString,
};

/* 当前异常的对象形态：用户对象原样返回，内建异常装成 DartExceptionBox（kind + message）。 */
AnyGC* d2c_ex_capture(void) {
    if (g_ex_obj != NULL) return g_ex_obj;
    DartExceptionBox* b = (DartExceptionBox*)gc_alloc(sizeof(DartExceptionBox), &DartExceptionBox_info);
    b->value.kind = g_ex_kind;
    b->value.message = g_ex_msg;
    return (AnyGC*)b;
}

/* 把 d2c_ex_capture 的结果重新抛出，kind 与对象身份都保持不变。 */
D2C_NORETURN void d2c_throw_error(AnyGC* error) {
    if (error != NULL && error->classInfo == &DartExceptionBox_info) {
        DartExceptionBox* b = (DartExceptionBox*)error;
        dart_throw_kind(b->value.kind, b->value.message);
    }
    if (error == NULL) dart_throw_kind(DART_EX_GENERIC, dstr_lit("async error"));
    if (error->classInfo == &DBoxStr_classInfo || error->classInfo == &StringBox_classInfo)
        dart_throw_kind(DART_EX_GENERIC, ((StringBox*)error)->value);
    dart_throw_obj(error);
}

D2C_NORETURN void d2c_rethrow_saved(int kind, string msg, AnyGC* obj) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = obj;
    dart_rethrow();
}

D2C_NORETURN void dart_rethrow(void) {
    if (g_ex_frame) {
        if (g_ex_frame->pins < g_pin_n) g_pin_n = g_ex_frame->pins;
        longjmp(g_ex_frame->buf, 1);
    }
    d2c_fatal("Unhandled exception:\n", dstr_chars(d2c_ex_text()));
}

uint64_t dart2cpp_type_id(const char* s) {
    uint64_t h = 14695981039346656037ULL;
    if (s == NULL) return h;
    while (*s) {
        h ^= (uint64_t)(uint8_t)(*s++);
        h *= 1099511628211ULL;
    }
    return h;
}

static string g_trace;

string d2c_trace_get(void) { return g_trace; }
void d2c_trace_set(string s) { g_trace = s; }

static void Promise_gcMark(AnyGC* obj, int flag) {
    d2c_mark_dval(((Promise*)obj)->value, flag);
    d2c_mark_child(((Promise*)obj)->errorObj, flag);
}

static bool d2c_is_str_box(AnyGC* error) {
    return error != NULL && (error->classInfo == &DBoxStr_classInfo || error->classInfo == &StringBox_classInfo);
}

/* 失败的 Promise：异步 catch 传进来的是文本，以当前异常状态为准；显式传对象则用该对象。 */
static void promise_fail(Promise* p, AnyGC* error) {
    p->failed = 1;
    p->done = 1;
    p->errorObj = (error == NULL || d2c_is_str_box(error)) && g_ex_kind != DART_EX_NONE ? d2c_ex_capture() : error;
    p->error = p->errorObj ? d2c_obj_to_string(p->errorObj) : dstr_lit("async error");
}
static const ClassInfo Promise_info = {
    .typeId = 11, .typeName = "Promise", .destroy = gc_destroy_free, .gcMark = Promise_gcMark,
};

Promise* promise_new(void) {
    return (Promise*)gc_alloc(sizeof(Promise), &Promise_info);
}
void promise_complete(Promise* p, AnyGC* value) {
    if (p == NULL) return;
    p->done = 1;
    p->value = value ? unbox_val(value) : dval_null();
}
void promise_completeException(Promise* p, AnyGC* error) {
    if (p == NULL) return;
    promise_fail(p, error);
}

AnyGC* _async_error = NULL;

string dstr_id(string s) { return s; }

DVal dval_id(DVal v) { return v; }
DVal dval_from_int(int v) { return dval_i64(v); }
DVal dval_from_ptr(void* p) { return p == NULL ? dval_null() : unbox_val((AnyGC*)p); }

int64_t dval_as_i64(DVal v) {
    if (v.kind == 1) return v.as.i64;
    if (v.kind == 2) return (int64_t)v.as.f64;
    if (v.kind == 3) return v.as.b ? 1 : 0;
    return 0;
}
double dval_as_f64(DVal v) {
    if (v.kind == 2) return v.as.f64;
    if (v.kind == 1) return (double)v.as.i64;
    return 0;
}
bool dval_as_bool(DVal v) {
    if (v.kind == 3) return v.as.b;
    return dval_as_i64(v) != 0;
}
string dval_as_str(DVal v) {
    switch (v.kind) {
        case 1: return dstr_from_i64(v.as.i64);
        case 2: return dstr_from_f64(v.as.f64);
        case 3: return dstr_from_bool(v.as.b);
        case 4: return v.as.str;
        case 5: return dstr_from_ptr(v.as.obj);
        default: return dstr_lit("null");
    }
}
AnyGC* dval_as_obj(DVal v) { return v.kind == 5 ? v.as.obj : NULL; }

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

string dstr_from_i64(int64_t v) {
    if (v == D2C_NULL_I64) return dstr_lit("null");
    char buf[24];
    char* p = buf + sizeof(buf);
    uint64_t u = v < 0 ? (uint64_t)0 - (uint64_t)v : (uint64_t)v;
    *--p = '\0';
    do { *--p = (char)('0' + u % 10); u /= 10; } while (u != 0);
    if (v < 0) *--p = '-';
    return dstr_cstr(p);
}
string dstr_from_int(int v) { return dstr_from_i64(v); }

/* Dart 的 double.toString：能回读的最短十进制；整数值补 ".0"；
   十进制指数 < -6 或 >= 21 时用 "1.5e-7" / "1e+21" 形式。 */
string dstr_from_f64(double v) {
    if (d2c_isnull_f64(v)) return dstr_lit("null");
    if (v != v) return dstr_lit("NaN");
    if (v > DBL_MAX) return dstr_lit("Infinity");
    if (v < -DBL_MAX) return dstr_lit("-Infinity");
    if (v == 0) return dstr_lit(1.0 / v < 0 ? "-0.0" : "0.0");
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
    return dstr_cstr(out);
}
string dstr_from_bool(bool v) { return dstr_lit(v ? "true" : "false"); }
string dstr_from_cstr(const char* s) { return dstr_cstr(s == NULL ? "" : s); }
string dstr_from_ptr(void* p) {
    if (p == NULL) return dstr_lit("null");
    AnyGC* o = (AnyGC*)p;
    const ClassInfo* ci = o->classInfo;
    if (ci == NULL) return dstr_lit("null");
    if (ci->toString != NULL) return ci->toString(o);
    DVal v = unbox_val(o);
    if (v.kind != 5) return dval_as_str(v);
    string parts[3] = {dstr_lit("Instance of '"), dstr_cstr(ci->typeName), dstr_lit("'")};
    return dstr_concat_n(3, parts);
}
string dstr_from_dval(DVal v) { return dval_as_str(v); }

void dart_print_i64(int64_t v) { dart_print_str(dstr_from_i64(v)); }
void dart_print_int(int v) { dart_print_str(dstr_from_int(v)); }
void dart_print_f64(double v) { dart_print_str(dstr_from_f64(v)); }
void dart_print_bool(bool v) { dart_print_str(dstr_from_bool(v)); }
void dart_print_dval(DVal v) { dart_print_str(dval_as_str(v)); }
void dart_print_ptr(void* p) { dart_print_str(dstr_from_ptr(p)); }
void dart_print_cstr(const char* s) { dart_print_str(dstr_from_cstr(s)); }

bool dstr_empty(string s) { return s.entry == NULL || s.entry->length == 0; }
int64_t dstr_len(string s) { return s.entry == NULL ? 0 : (int64_t)s.entry->length; }
int dstr_at(string s, int64_t i) {
    if (s.entry == NULL || i < 0 || (size_t)i >= s.entry->length) return 0;
    return (unsigned char)s.entry->data[i];
}
string dstr_from_char(int c) {
    char buf[1] = {(char)c};
    return dstr_intern(buf, 1);
}
string dstr_from_buf(const char* p, size_t n) {
    if (p == NULL || n == 0) return dstr_lit("");
    return dstr_intern(p, n);
}
int64_t dstr_find(string s, string sub) {
    const char* h = dstr_chars(s);
    const char* n = dstr_chars(sub);
    const char* at = strstr(h, n);
    if (at == NULL) return -1;
    return (int64_t)(at - h);
}
string dstr_substr2(string s, int64_t start, int64_t len) {
    if (s.entry == NULL || start < 0 || len <= 0) return dstr_lit("");
    if ((size_t)start >= s.entry->length) return dstr_lit("");
    size_t n = (size_t)len;
    if ((size_t)start + n > s.entry->length) n = s.entry->length - (size_t)start;
    return dstr_intern(s.entry->data + start, n);
}
string dstr_substr(string s, int64_t start) {
    if (s.entry == NULL || start < 0) return dstr_lit("");
    if ((size_t)start >= s.entry->length) return dstr_lit("");
    return dstr_substr2(s, start, (int64_t)(s.entry->length - (size_t)start));
}

static string dstr_map_chars(string s, int upper) {
    if (s.entry == NULL || s.entry->length == 0) return dstr_lit("");
    char* buf = (char*)d2c_xalloc(s.entry->length + 1);
    for (size_t i = 0; i < s.entry->length; i++) {
        char c = s.entry->data[i];
        if (upper && c >= 'a' && c <= 'z') c = (char)(c - 32);
        if (!upper && c >= 'A' && c <= 'Z') c = (char)(c + 32);
        buf[i] = c;
    }
    buf[s.entry->length] = 0;
    string out = dstr_intern(buf, s.entry->length);
    d2c_free(buf);
    return out;
}
string string_toUpper_impl(string s) { return dstr_map_chars(s, 1); }

string string_replaceFirst_impl(string s, string from, string to, int64_t start) {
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
        string out = dstr_intern(buf, outn);
        d2c_free(buf);
        return out;
    }
    return s;
}

string string_replaceRange_impl(string s, int64_t start, int64_t end, string repl) {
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
    string out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}

string string_pad_impl(string s, int64_t width, string pad, int left) {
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
    string out = dstr_intern(buf, outn);
    d2c_free(buf);
    return out;
}

static string dstr_trim_side(string s, int left) {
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

string string_trimLeft_impl(string s) { return dstr_trim_side(s, 1); }
string string_trimRight_impl(string s) { return dstr_trim_side(s, 0); }

int64_t string_lastIndexOf_impl(string s, string pat, int64_t from) {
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

int64_t string_codeUnitAt_impl(string s, int64_t index) {
    if (s.entry == NULL || index < 0 || (size_t)index >= s.entry->length) return 0;
    return (unsigned char)s.entry->data[index];
}

string string_toLower_impl(string s) { return dstr_map_chars(s, 0); }

RegExp* dregexp_new(string pattern, bool multiLine, bool caseSensitive, bool unicode, bool dotAll) {
    RegExp* re = (RegExp*)gc_alloc(sizeof(RegExp), NULL);
    re->pattern = pattern;
    re->multiLine = multiLine;
    re->caseSensitive = caseSensitive;
    re->unicode = unicode;
    re->dotAll = dotAll;
    return re;
}

string string_replaceAll_str(string s, string from, string to) {
    if (from.entry == NULL || from.entry->length == 0) return s;
    const char* h = dstr_chars(s);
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
            if (tn > 0) memcpy(buf + n, dstr_chars(to), tn);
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
    string out = dstr_intern(buf, n);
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

string string_replaceAll_re(string s, RegExp* re, string to) {
    const char* h = dstr_chars(s);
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
            if (tn > 0) memcpy(buf + n, dstr_chars(to), tn);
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
    string out = dstr_intern(buf, n);
    d2c_free(buf);
    return out;
}

DList* string_split_re(string s, RegExp* re) {
    DList* out = dlist_new();
    const char* h = dstr_chars(s);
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

DList* string_split_str(string s, string sep) {
    DList* out = dlist_new();
    const char* h = dstr_chars(s);
    size_t hn = s.entry == NULL ? 0 : s.entry->length;
    size_t sn = sep.entry == NULL ? 0 : sep.entry->length;
    if (sn == 0) {
        for (size_t i = 0; i < hn; i++) darray_push(out->data, dval_str_impl(dstr_from_char((unsigned char)h[i])));
        return out;
    }
    size_t i = 0;
    while (i <= hn) {
        const char* at = strstr(h + i, dstr_chars(sep));
        size_t end = at == NULL ? hn : (size_t)(at - h);
        darray_push(out->data, dval_str_impl(dstr_intern(h + i, end - i)));
        if (at == NULL) break;
        i = end + sn;
    }
    return out;
}

void string_buffer_write(StringBuffer* b, string s) {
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

bool promise_isCompleted(Promise* p) { return p != NULL && p->done; }
bool promise_isPending(Promise* p) { return p != NULL && !p->done && !p->failed; }
bool promise_isError(Promise* p) { return p != NULL && p->failed; }
DVal promise_typedResult(Promise* p) { return p == NULL ? dval_null() : p->value; }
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
        dart_throw_kind(DART_EX_STATE, dstr_lit("delayed task queue full"));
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
    return p;
}
void promise_addKeepAlive(Promise* p, AnyGC* keep) {
    (void)p;
    (void)keep;
}
/* 只处理已失败的 source；回调抛出的异常变成新 Promise 的失败。 */
Promise* promise_catchError(Promise* source, void* callback) {
    if (source == NULL || !source->failed || callback == NULL) return source;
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

static void TupleBox_gcMark(AnyGC* obj, int flag) {
    TupleBox* t = (TupleBox*)obj;
    for (int i = 0; i < t->count; i++) d2c_mark_dval(t->items[i], flag);
}

/* "(1, 2, name: x)"：命名字段名取自逗号分隔的 names。 */
static string TupleBox_toString(AnyGC* obj) {
    TupleBox* t = (TupleBox*)obj;
    string* parts = (string*)d2c_xalloc(sizeof(string) * (size_t)(4 * t->count + 2));
    const char* name = t->names;
    char buf[64];
    int k = 0;
    parts[k++] = dstr_lit("(");
    for (int i = 0; i < t->count; i++) {
        if (i) parts[k++] = dstr_lit(", ");
        if (i >= t->npos && name != NULL && *name) {
            const char* end = strchr(name, ',');
            size_t len = end ? (size_t)(end - name) : strlen(name);
            if (len > sizeof buf - 1) len = sizeof buf - 1;
            memcpy(buf, name, len);
            buf[len] = '\0';
            parts[k++] = dstr_cstr(buf);
            parts[k++] = dstr_lit(": ");
            name = end ? end + 1 : name + len;
        }
        parts[k++] = dval_as_str(t->items[i]);
    }
    parts[k++] = dstr_lit(")");
    string out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}

static const ClassInfo TupleBox_info = {
    .typeName = "Record", .destroy = gc_destroy_free, .gcMark = TupleBox_gcMark,
    .toString = TupleBox_toString,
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
    DMap* map = (DMap*)obj;
    if (map->keys == NULL) return NULL;
    int i = dmap_find(map, unbox_val(key));
    if (i < 0) return NULL;
    return box_val(map->values->items[i]);
}

void d2c_dyn_set_index(AnyGC* obj, AnyGC* key, AnyGC* value) {
    if (obj == NULL || ((DMap*)obj)->keys == NULL) return;
    DMap* map = (DMap*)obj;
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
        int c = n == 0 ? 0 : memcmp(dstr_chars(a.as.str), dstr_chars(b.as.str), n);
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

string string_trim(string s) {
    if (s.entry == NULL) return s;
    size_t b = 0;
    size_t e = s.entry->length;
    while (b < e && (s.entry->data[b] == ' ' || s.entry->data[b] == '\n' || s.entry->data[b] == '\t')) b++;
    while (e > b && (s.entry->data[e - 1] == ' ' || s.entry->data[e - 1] == '\n' || s.entry->data[e - 1] == '\t')) e--;
    return dstr_intern(s.entry->data + b, e - b);
}

const char* dstr_c_str(string s) { return dstr_chars(s); }

StringBox* StringBox_init(StringBox* self, string v) {
    if (self == NULL) return NULL;
    self->value = v;
    self->base.classInfo = &StringBox_classInfo;
    return self;
}

static void StringBuffer_mark(AnyGC* obj, int flag) {
    (void)obj;
    (void)flag;
}

static void StringBuffer_destroy(AnyGC* obj) {
    StringBuffer* b = (StringBuffer*)obj;
    d2c_free(b->data);
    b->data = NULL;
    b->length = 0;
}

static string StringBuffer_toString(AnyGC* obj) {
    StringBuffer* b = (StringBuffer*)obj;
    return b->data == NULL ? dstr_lit("") : dstr_intern(b->data, (size_t)b->length);
}

const ClassInfo StringBuffer_classInfo = {
    .typeName = "StringBuffer",
    .destroy = StringBuffer_destroy,
    .gcMark = StringBuffer_mark,
    .toString = StringBuffer_toString,
};

StringBuffer* StringBuffer_init(StringBuffer* self) {
    if (self == NULL) return NULL;
    self->base.classInfo = &StringBuffer_classInfo;
    self->data = NULL;
    self->length = 0;
    return self;
}

string d2c_runtime_type(AnyGC* p) {
    if (p == NULL || p->classInfo == NULL || p->classInfo->typeName == NULL) {
        return dstr_lit("Object");
    }
    return dstr_lit(p->classInfo->typeName);
}

string d2c_obj_to_string(void* p) {
    AnyGC* o = (AnyGC*)p;
    if (o != NULL && o->classInfo != NULL && o->classInfo->toString != NULL) {
        return o->classInfo->toString(o);
    }
    return dstr_lit("");
}

__attribute__((weak))
GlobalScheduler* GlobalScheduler_instance(void) { return &g_scheduler; }

__attribute__((weak))
GlobalScheduler* GlobalScheduler_new__(GlobalScheduler* this_) {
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
void GlobalScheduler_tick(GlobalScheduler* this_) {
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
void GlobalScheduler_reset(GlobalScheduler* this_) {
    if (this_ == NULL) this_ = &g_scheduler;
    this_->_currentTick = 0;
    g_delay_n = 0;
    g_active_n = 0;
}

__attribute__((weak))
void GlobalScheduler_registerActivePromise(GlobalScheduler* this_, Promise* promise) {
    (void)this_;
    if (promise == NULL || g_active_n >= D2C_Q) return;
    /* 直接登记的 Promise 没有 step。挂一个空机器会误步进。
       状态机走 AsyncStateMachine_start。这里只保证队列里有事可做，
       让 sm_await 不会在 Promise 尚未完成时立刻放弃。 */
    (void)promise;
}

__attribute__((weak))
void GlobalScheduler_registerDelayedTask(GlobalScheduler* this_, int64_t delayTicks, DFn* callback) {
    (void)this_;
    d2c_queue_delay(delayTicks, (AnyGC*)callback, NULL);
}

__attribute__((weak))
bool GlobalScheduler_get_hasActiveTasks(GlobalScheduler* this_) {
    (void)this_;
    return g_active_n > 0 || g_delay_n > 0;
}

__attribute__((weak))
DVal sm_await(Promise* p) {
    if (p == NULL) {
        dart_throw_kind(DART_EX_STATE, dstr_lit("sm_await: null promise"));
        return dval_null();
    }
    if (p->base.classInfo != &Promise_info) return unbox_val((AnyGC*)p);
    for (int n = 0; n < 100000; n++) {
        if (p->failed) d2c_throw_error(p->errorObj);
        if (p->done) return p->value;
        if (n > 0 && !GlobalScheduler_get_hasActiveTasks(&g_scheduler)) break;
        GlobalScheduler_tick(&g_scheduler);
    }
    if (p->failed) d2c_throw_error(p->errorObj);
    if (p->done) return p->value;
    dart_throw_kind(DART_EX_STATE, dstr_lit("sm_await: not completed"));
    return dval_null();
}

__attribute__((weak))
void AsyncStateMachine_completeWith(void* self, DVal value) {
    D2C_SM* sm = (D2C_SM*)self;
    if (sm == NULL || sm->promise == NULL) return;
    if (value.kind == 5) value = unbox_val(value.as.obj);
    sm->promise->done = 1;
    sm->promise->failed = 0;
    sm->promise->value = value;
}

__attribute__((weak))
void AsyncStateMachine_completeWithError(void* self, AnyGC* error) {
    D2C_SM* sm = (D2C_SM*)self;
    if (sm == NULL || sm->promise == NULL) return;
    promise_fail(sm->promise, error);
}

__attribute__((weak))
Promise* AsyncStateMachine_start(void* self) {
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

static string d2c_format(const char* fmt, ...) {
    char buf[128];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof buf, fmt, ap);
    va_end(ap);
    return dstr_from_buf(buf, strlen(buf));
}

string double_toStringAsFixed(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    if (fracDigits > 16) fracDigits = 16;
    return d2c_format("%.*f", (int)fracDigits, value);
}

string double_toStringAsPrecision(double value, int64_t precision) {
    if (precision <= 0) precision = 1;
    if (precision > 16) precision = 16;
    return d2c_format("%.*g", (int)precision, value);
}

string double_toStringAsExponential(double value, int64_t fracDigits) {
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
    return dstr_cstr(buf);
}

string int_toRadixString(int64_t value, int64_t radix) {
    if (radix < 2 || radix > 36) {
        dart_throw_kind(DART_EX_ARGUMENT, dstr_lit("Radix out of range"));
        return dstr_lit("");
    }
    if (value == 0) return dstr_lit("0");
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
    return dstr_from_buf(buf, (size_t)idx);
}

string string_fromCharCode(int64_t code) {
    char c = (char)code;
    return dstr_from_buf(&c, 1);
}

/* Dart 的 parse 允许首尾空白，其余字符必须整体合法；0x 前缀按十六进制。 */
static bool parse_tail_ok(const char* end) {
    while (*end == ' ' || *end == '\t' || *end == '\n' || *end == '\r') end++;
    return *end == '\0';
}

int64_t string_toInt(string s) {
    const char* p = dstr_chars(s);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    const char* digits = p + (*p == '-' || *p == '+');
    int base = digits[0] == '0' && (digits[1] == 'x' || digits[1] == 'X') ? 16 : 10;
    char* end = NULL;
    long long v = strtoll(p, &end, base);
    if (end == p || !parse_tail_ok(end) || *digits == ' ')
        dart_throw_kind(DART_EX_FORMAT, dstr_lit(base == 16 ? "Invalid radix-16 number" : "Invalid radix-10 number"));
    return (int64_t)v;
}

double string_toDouble(string s) {
    const char* p = dstr_chars(s);
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    char* end = NULL;
    double v = strtod(p, &end);
    if (end == p || !parse_tail_ok(end)) dart_throw_kind(DART_EX_FORMAT, dstr_lit("Invalid double"));
    return v;
}

/* ── 宿主原生符号注册表 ──
   句柄 = 已打开库名下标 + 1；函数 id = (表下标 << 16 | 表内下标) + 1。 */

#ifndef D2C_HOST_TABLES
#define D2C_HOST_TABLES 8
#endif
#ifndef D2C_HOST_LIBS
#define D2C_HOST_LIBS 16
#endif

static const dart2cpp_host_symbol* g_host_tab[D2C_HOST_TABLES];
static int g_host_len[D2C_HOST_TABLES];
static int g_host_tabs;
static const char* g_host_lib[D2C_HOST_LIBS];
static int g_host_lib_n;
static bool g_host_ready;

__attribute__((weak)) void dart2cpp_host_init(void) {}

void dart2cpp_register_host_symbols(const dart2cpp_host_symbol* table, int count) {
    if (table == NULL || count <= 0) return;
    if (g_host_tabs >= D2C_HOST_TABLES || count > 0xFFFF)
        d2c_fatal("dart2c: host symbol table limit exceeded", NULL);
    g_host_tab[g_host_tabs] = table;
    g_host_len[g_host_tabs] = count;
    g_host_tabs++;
}

int64_t dart2cppHostLoadLibrary(string name) {
    if (!g_host_ready) {
        g_host_ready = true;
        dart2cpp_host_init();
    }
    const char* p = dstr_chars(name);
    if (p == NULL) return 0;
    for (int t = 0; t < g_host_tabs; t++) {
        for (int i = 0; i < g_host_len[t]; i++) {
            const char* lib = g_host_tab[t][i].library;
            if (lib == NULL || strstr(p, lib) == NULL) continue;
            for (int h = 0; h < g_host_lib_n; h++)
                if (strcmp(g_host_lib[h], lib) == 0) return h + 1;
            if (g_host_lib_n >= D2C_HOST_LIBS) d2c_fatal("dart2c: too many native libraries", NULL);
            g_host_lib[g_host_lib_n++] = lib;
            return g_host_lib_n;
        }
    }
    return 0;
}

int64_t dart2cppHostLoadedCount(void) { return g_host_lib_n; }

int64_t dart2cppHostLookup(int64_t handle, string symbol) {
    const char* p = dstr_chars(symbol);
    if (p == NULL || handle <= 0 || handle > g_host_lib_n) return 0;
    const char* lib = g_host_lib[handle - 1];
    for (int t = 0; t < g_host_tabs; t++) {
        for (int i = 0; i < g_host_len[t]; i++) {
            const dart2cpp_host_symbol* e = &g_host_tab[t][i];
            if (e->library != NULL && e->name != NULL && strcmp(e->library, lib) == 0 && strcmp(e->name, p) == 0)
                return ((int64_t)t << 16 | i) + 1;
        }
    }
    return 0;
}

void dart2cppHostCall(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out) {
    if (out == NULL) return;
    memset(out, 0, sizeof *out);
    if (fn <= 0) return;
    int t = (int)((fn - 1) >> 16);
    int i = (int)((fn - 1) & 0xFFFF);
    if (t >= g_host_tabs || i >= g_host_len[t] || g_host_tab[t][i].fn == NULL) return;
    g_host_tab[t][i].fn(args, argc, out);
}

Promise* Promise_resolved_impl(AnyGC* value) {
    Promise* p = promise_new();
    promise_complete(p, value);
    return p;
}

DList* list_generated(int64_t count, AnyGC* gen) {
    DList* xs = dlist_new();
    DFn* fn = (DFn*)gen;
    for (int64_t i = 0; i < count; i++) {
        AnyGC* boxed = NULL;
        if (fn != NULL && fn->fnPtr != NULL) {
            boxed = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)(gen, _box_i64_impl(i));
        }
        dlist_push_val(xs, boxed == NULL ? dval_null() : unbox_val(boxed));
    }
    return xs;
}

bool iterator_moveNext(AnyGC* it) {
    DIter* d = (DIter*)it;
    if (d == NULL || d->base.classInfo != &DIter_info) return false;
    if (d->xs == NULL || d->xs->data == NULL) return false;
    if (d->index + 1 >= d->xs->data->length) return false;
    d->index++;
    return true;
}
AnyGC* iterator_current(AnyGC* it) {
    DIter* d = (DIter*)it;
    if (d == NULL || d->base.classInfo != &DIter_info) return NULL;
    if (d->xs == NULL || d->xs->data == NULL) return NULL;
    if (d->index < 0 || d->index >= d->xs->data->length) return NULL;
    return box_val(d->xs->data->items[d->index]);
}
/* ClassInfo 约定（生成代码按此填写）：
 *   parent   — 真实超类的 ClassInfo；适配器里则是它所代表的接口。
 *   inherits — 本类视图链：本类自身，再是每个（传递）接口的适配器
 *              （布局同接口、槽位指向本类实现）和混入的 ClassInfo。
 * 超类与子类前缀布局一致，所以按超类调用直接用对象自己的 ClassInfo。 */
const ClassInfo* _ifaceAdapter(AnyGC* obj, const ClassInfo* iface) {
    if (obj == NULL) return NULL;
    const ClassInfo* ci = obj->classInfo;
    if (ci == NULL || iface == NULL || ci == iface) return ci;
    for (const InheritNode* n = ci->inherits; n != NULL; n = n->next) {
        const ClassInfo* v = n->info;
        if (v != NULL && v != ci && (v == iface || v->parent == iface)) return v;
    }
    return ci;
}

bool d2c_ci_is(const ClassInfo* ci, const ClassInfo* target) {
    if (target == NULL) return false;
    for (const ClassInfo* c = ci; c != NULL; c = c->parent) {
        if (c == target || (c->typeId == target->typeId && c->typeId != 0)) return true;
        for (const InheritNode* n = c->inherits; n != NULL; n = n->next) {
            const ClassInfo* v = n->info;
            if (v == NULL || v == c) continue;
            if (v == target || v->parent == target) return true;
        }
    }
    return false;
}
bool d2c_is_class_ptr(const void* p, const ClassInfo* target, bool allow_null) {
    if (p == NULL) return allow_null;
    return d2c_ci_is(((const AnyGC*)p)->classInfo, target);
}
bool d2c_is_class_dval(DVal v, const ClassInfo* target, bool allow_null) {
    if (v.kind == 0) return allow_null;
    return v.kind == 5 && d2c_is_class_ptr(v.as.obj, target, allow_null);
}

static bool d2c_kind_matches(DVal v, int kind, bool allow_null) {
    switch (v.kind) {
        case 0: return allow_null;
        case 1: return kind == D2C_IS_INT || kind == D2C_IS_NUM;
        case 2: return kind == D2C_IS_DOUBLE || kind == D2C_IS_NUM;
        case 3: return kind == D2C_IS_BOOL;
        case 4: return kind == D2C_IS_STRING;
        default: break;
    }
    const ClassInfo* ci = v.as.obj == NULL ? NULL : v.as.obj->classInfo;
    if (ci == NULL) return allow_null;
    switch (kind) {
        case D2C_IS_LIST: return ci == (const ClassInfo*)&DList_info;
        case D2C_IS_SET: return ci == (const ClassInfo*)&DSet_info;
        case D2C_IS_MAP: return ci == (const ClassInfo*)&DMap_info;
        default: return false;
    }
}
bool d2c_is_kind_dval(DVal v, int kind, bool allow_null) {
    if (v.kind == 5 && v.as.obj != NULL) v = unbox_val(v.as.obj);
    return d2c_kind_matches(v, kind, allow_null);
}
bool d2c_is_kind_ptr(const void* p, int kind, bool allow_null) {
    if (p == NULL) return allow_null;
    return d2c_kind_matches(unbox_val((AnyGC*)p), kind, allow_null);
}
Promise* _PromiseThen_call(AnyGC* promise, AnyGC* onValue) {
    Promise* src = (Promise*)promise;
    if (src == NULL) return NULL;
    if (src->failed) {
        Promise* n = promise_new();
        n->failed = 1;
        n->done = 1;
        n->error = src->error;
        n->errorObj = src->errorObj;
        return n;
    }
    if (!src->done || onValue == NULL) return src;
    DFn* fn = (DFn*)onValue;
    if (fn->fnPtr == NULL) return src;
    AnyGC* result = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)(onValue, box_val(src->value));
    if (result != NULL && result->classInfo == &Promise_info) return (Promise*)result;
    Promise* n = promise_new();
    promise_complete(n, result);
    return n;
}
AnyGC* stream_to_list_promise(AnyGC* stream) {
    Promise* p = promise_new();
    promise_complete(p, stream);
    return (AnyGC*)p;
}
DateTime* DateTime_now(void) {
    DateTime* d = (DateTime*)gc_alloc(sizeof(DateTime), NULL);
    if (d == NULL) return NULL;
    d->micros = d2c_platform_time_us();
    return d;
}
string string_fromCharCodes(AnyGC* list) {
    DList* xs = (DList*)list;
    if (xs == NULL || xs->data == NULL || xs->data->length <= 0) return dstr_lit("");
    int n = xs->data->length;
    char* buf = (char*)d2c_xalloc((size_t)n);
    if (buf == NULL) return dstr_lit("");
    for (int i = 0; i < n; i++) buf[i] = (char)dval_as_i64(xs->data->items[i]);
    string s = dstr_intern(buf, (size_t)n);
    d2c_free(buf);
    return s;
}
void string_buffer_writeln(StringBuffer* sb, string value) {
    string_buffer_write(sb, value);
    string_buffer_write(sb, dstr_lit("\n"));
}
int64_t duration_ticks(int64_t ms) {
    int64_t t = (ms >= 0) ? (ms + 9) / 10 : ms / 10;
    if (t < 1) return 1;
    if (t > 100000) return 100000;
    return t;
}
Duration* Duration_milliseconds(int64_t ms) {
    Duration* d = (Duration*)gc_alloc(sizeof(Duration), NULL);
    if (d == NULL) return NULL;
    d->micros = ms * 1000;
    return d;
}
DMap* fromEntries(AnyGC* entries) {
    DList* xs = (DList*)entries;
    DMap* m = dmap_new();
    if (xs == NULL || xs->data == NULL) return m;
    for (int i = 0; i < xs->data->length; i++) {
        if (xs->data->items[i].kind != 5 || xs->data->items[i].as.obj == NULL) continue;
        DMapEntry* en = (DMapEntry*)xs->data->items[i].as.obj;
        darray_push(m->keys, en->key);
        darray_push(m->values, en->value);
        dmap_index_new(m, m->keys->length - 1);
    }
    return m;
}
