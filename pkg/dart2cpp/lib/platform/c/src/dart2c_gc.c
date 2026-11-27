/* dart2c_gc.c — 标记清除、精确根、整数取模。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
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
    /* 不小于 s 的 2 的幂。s >= 16，s-1 不会是 0。 */
    uint32_t p = 1u << (32 - __builtin_clz(s - 1u));
    return (int)(31 - __builtin_clz(p)) - 4;
}

static uint32_t class_bytes(int c) { return 16u << c; }

enum { D2C_PIN_STATIC_N = 256 };
static AnyGC** d2c_pin_static[D2C_PIN_STATIC_N];
AnyGC*** d2c_pin_at = d2c_pin_static;
int d2c_pin_n = 0;
int d2c_pin_cap = D2C_PIN_STATIC_N;
static int d2c_pin_heap = 0;
static AnyGC** g_globals = NULL;
static int g_global_n = 0;
static int g_global_cap = 0;

void d2c_pin_grow(void) {
    int ncap = d2c_pin_cap * 2;
    AnyGC*** neu = (AnyGC***)d2c_xalloc((size_t)ncap * sizeof(AnyGC**));
    memcpy(neu, d2c_pin_at, (size_t)d2c_pin_n * sizeof(AnyGC**));
    if (d2c_pin_heap) d2c_free(d2c_pin_at);
    d2c_pin_at = neu;
    d2c_pin_cap = ncap;
    d2c_pin_heap = 1;
}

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

void d2c_unpin_cleanup(void* slot_ptr) {
    (void)slot_ptr;
    if (d2c_pin_n > 0) d2c_pin_n--;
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

int d2c_pin_depth(void) { return d2c_pin_n; }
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

void d2c_mark_scheduler(int flag);
void d2c_forget_types(AnyGC* obj);

/* 纤程栈被 ASan 当成真栈，帧红区在这块 malloc 里面。扫描前跳过红区，避免把红区读出来。 */
#if defined(__has_feature)
#  if __has_feature(address_sanitizer)
#    define D2C_GC_ASAN 1
#  endif
#endif
#ifdef __SANITIZE_ADDRESS__
#  define D2C_GC_ASAN 1
#endif
#ifdef D2C_GC_ASAN
void* __asan_region_is_poisoned(void* beg, size_t size);
#endif

void d2c_mark_conservative(const void* p, size_t n, int flag) {
    if (p == NULL || n < sizeof(uintptr_t)) return;
    const char* b = (const char*)p;
    size_t off = 0;
    while (off + sizeof(uintptr_t) <= n) {
#ifdef D2C_GC_ASAN
        if (__asan_region_is_poisoned((void*)(b + off), sizeof(uintptr_t)) != NULL) {
            off += sizeof(uintptr_t);
            continue;
        }
#endif
        uintptr_t bits = 0;
        memcpy(&bits, b + off, sizeof(bits));
        off += sizeof(uintptr_t);
        if (bits < 4096) continue;
        void* q = (void*)bits;
        for (AnyGC* it = g_objects; it != NULL; it = header_of(it)->next) {
            if ((void*)it == q) {
                d2c_mark_child(it, flag);
                break;
            }
        }
    }
}

void gc_collect(void) {
    int flag = g_mark++;
    if (g_mark == 0) g_mark = 1;
    d2c_mark_scheduler(flag);
    for (int i = 0; i < g_global_n; i++) d2c_mark_child(g_globals[i], flag);
    d2c_mark_child(g_ex_obj, flag);
    for (int i = 0; i < d2c_pin_n; i++) {
        d2c_mark_child(*d2c_pin_at[i], flag);
    }
    AnyGC** prev = &g_objects;
    AnyGC* it = g_objects;
    while (it != NULL) {
        GcHeader* h = header_of(it);
        AnyGC* next = h->next;
        if (it->gcFlag != flag) {
            d2c_forget_types(it);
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
                     label != NULL ? label : "", alive, d2c_pin_n);
    if (n > 0) d2c_platform_write(2, buf, (size_t)n < sizeof buf ? (size_t)n : sizeof buf - 1);
    return alive;
}

D2C_NORETURN void dart_throw_state(const char* msg) {
    dart_throw_kind(DART_EX_STATE, string_intern_c_str(msg != NULL ? msg : ""));
}

int64_t d2c_mod_i64(int64_t a, int64_t b) {
    if (b == 0) dart_throw_kind(DART_EX_GENERIC, string_lit("IntegerDivisionByZeroException"));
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

