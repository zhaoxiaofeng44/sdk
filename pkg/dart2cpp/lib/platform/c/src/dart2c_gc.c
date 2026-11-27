/* dart2c_gc.c — 标记清除 GC、精确根、异常帧（setjmp/longjmp）、取模。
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

static GcHeader* header_of(AnyGC* obj) { return ((GcHeader*)obj) - 1; }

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
    if (obj != NULL) d2c_free(header_of(obj));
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

/* ── 异常状态（需被 GC 标记，保留对象身份） ── */
int g_ex_kind = DART_EX_NONE;
String g_ex_msg;
DExFrame* g_ex_frame = NULL;
static AnyGC* g_ex_obj = NULL;

/* 纤程栈被 ASan 当成真栈，帧红区在这块 malloc 里面。扫描前跳过红区，避免触发读越界。 */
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

static void d2c_mark_conservative(const void* p, size_t n, int flag) {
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
    for (int i = 0; i < d2c_pin_n; i++) d2c_mark_child(*d2c_pin_at[i], flag);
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
    int alive = 0;
    for (AnyGC* it = g_objects; it != NULL; it = header_of(it)->next) alive++;
    char buf[96];
    int n = snprintf(buf, sizeof buf, "[GC:%s] alive=%d roots=%d\n",
                     label != NULL ? label : "", alive, d2c_pin_n);
    if (n > 0) d2c_platform_write(2, buf, (size_t)n < sizeof buf ? (size_t)n : sizeof buf - 1);
    return alive;
}

/* ── 异常抛出与捕获 ── */
static String d2c_ex_text_of(int kind, String msg) {
    static const char* const prefix[] = {
        "", "Bad state: ", "Invalid argument(s): ", "RangeError: ", "FormatException: ", "",
    };
    if (kind < 0 || kind > DART_EX_GENERIC || prefix[kind][0] == '\0') return msg;
    return string_plus_impl(string_lit(prefix[kind]), msg);
}

String d2c_ex_text(void) { return d2c_ex_text_of(g_ex_kind, g_ex_msg); }
AnyGC* d2c_ex_object(void) { return g_ex_obj; }

D2C_NORETURN D2C_COLD void dart_rethrow(void) {
    if (g_ex_frame) {
        if (g_ex_frame->pins < d2c_pin_n) d2c_pin_n = g_ex_frame->pins;
        longjmp(g_ex_frame->buf, 1);
    }
    d2c_fatal("Unhandled exception:\n", string_chars(d2c_ex_text()));
}

D2C_NORETURN D2C_COLD void dart_throw_kind(int kind, String msg) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = NULL;
    dart_rethrow();
}

D2C_NORETURN void dart_throw_state(const char* msg) {
    dart_throw_kind(DART_EX_STATE, string_intern_c_str(msg != NULL ? msg : ""));
}

D2C_NORETURN void dart_throw_obj(AnyGC* obj) {
    String text = d2c_obj_to_string(obj);
    g_ex_kind = DART_EX_GENERIC;
    g_ex_msg = text;
    g_ex_obj = obj;
    dart_rethrow();
}

D2C_NORETURN void d2c_rethrow_saved(int kind, String msg, AnyGC* obj) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = obj;
    dart_rethrow();
}

static String dart_exception_box_to_string(AnyGC* obj) {
    DartExceptionBox* b = (DartExceptionBox*)obj;
    return d2c_ex_text_of(b->value.kind, b->value.message);
}

static const ClassInfo DartExceptionBox_info = {
    .typeName = "Exception", .destroy = gc_destroy_free, .toString = dart_exception_box_to_string,
};

AnyGC* d2c_ex_capture(void) {
    if (g_ex_obj != NULL) return g_ex_obj;
    DartExceptionBox* b = (DartExceptionBox*)gc_alloc(sizeof(DartExceptionBox), &DartExceptionBox_info);
    b->value.kind = g_ex_kind;
    b->value.message = g_ex_msg;
    return (AnyGC*)b;
}

D2C_NORETURN void d2c_throw_error(AnyGC* error) {
    if (error != NULL && error->classInfo == &DartExceptionBox_info) {
        DartExceptionBox* b = (DartExceptionBox*)error;
        dart_throw_kind(b->value.kind, b->value.message);
    }
    if (error == NULL) dart_throw_kind(DART_EX_GENERIC, string_lit("async error"));
    if (error->classInfo == &StringBox_classInfo)
        dart_throw_kind(DART_EX_GENERIC, ((StringBox*)error)->value);
    dart_throw_obj(error);
}

/* ── 取模与跟踪缓冲 ── */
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
