/* dart2c_async.c — Promise、微任务/定时调度器、纤程协程、泛型类型参数名表。
 * 由 dart2c.c 包含，不是独立翻译单元。 */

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
#define D2C_Q 64

typedef struct D2C_Delay {
    int64_t due;
    AnyGC* fn;
    Promise* complete;
} D2C_Delay;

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
    int started, done, queued;
    int pin_base, saved_n, saved_cap;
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

static int64_t g_tick;
static D2C_Delay g_delay[D2C_Q];
static int g_delay_n;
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

static void d2c_promise_ready(Promise* p);
static void d2c_arm_exit(void);
static void d2c_listen_catch(Promise* src, AnyGC* cb, Promise* next);
static void d2c_fiber_enter_task(void* vp);
static void d2c_pump(Promise* until);

static AnyGC* d2c_call0(AnyGC* fn) {
    if (fn == NULL) return NULL;
    D2CFnPtr fp = ((DFn*)fn)->fnPtr;
    return fp == NULL ? NULL : ((AnyGC* (*)(AnyGC*))fp)(fn);
}

/* ── Promise ── */
static void promise_gc_mark(AnyGC* obj, int flag) {
    d2c_mark_dval(((Promise*)obj)->value, flag);
    d2c_mark_child(((Promise*)obj)->errorObj, flag);
}
static const ClassInfo Promise_info = {
    .typeId = 11, .typeName = "Promise", .destroy = gc_destroy_free, .gcMark = promise_gc_mark,
};
Promise* promise_new(void) { return (Promise*)gc_alloc(sizeof(Promise), &Promise_info); }
Promise* promise_resolved_impl(AnyGC* value) {
    Promise* p = promise_new();
    promise_complete(p, value);
    return p;
}
static void promise_fail(Promise* p, AnyGC* error) {
    if (p == NULL) return;
    int was = p->done || p->failed;
    p->failed = 1;
    p->done = 1;
    bool is_str_box = error != NULL && error->classInfo == &StringBox_classInfo;
    p->errorObj = (error == NULL || is_str_box) && g_ex_kind != DART_EX_NONE ? d2c_ex_capture() : error;
    p->error = p->errorObj ? d2c_obj_to_string(p->errorObj) : string_lit("async error");
    if (!was) d2c_promise_ready(p);
}
void promise_complete(Promise* p, AnyGC* value) {
    if (p == NULL) return;
    int was = p->done || p->failed;
    p->done = 1;
    p->value = value ? unbox_val(value) : dval_null();
    if (!was) d2c_promise_ready(p);
}
void promise_complete_exception(Promise* p, AnyGC* error) { promise_fail(p, error); }
bool promise_is_completed(Promise* p) { return p != NULL && p->done; }
bool promise_is_pending(Promise* p)   { return p != NULL && !p->done && !p->failed; }
bool promise_is_error(Promise* p)     { return p != NULL && p->failed; }
DVal promise_typed_result(Promise* p) { return p == NULL ? dval_null() : p->value; }
void promise_add_keep_alive(Promise* p, AnyGC* keep) { (void)p; (void)keep; }

Promise* promise_delayed(int64_t ticks, AnyGC* computation) {
    Promise* p = promise_new();
    if (g_delay_n >= D2C_Q) dart_throw_kind(DART_EX_STATE, string_lit("delayed task queue full"));
    g_delay[g_delay_n].due = g_tick + (ticks < 0 ? 0 : ticks);
    g_delay[g_delay_n].fn = computation;
    g_delay[g_delay_n].complete = p;
    g_delay_n++;
    d2c_arm_exit();
    return p;
}

/* ── 监听器与微任务/定时器队列 ── */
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
/* 宿主退出路径的排水钩子：裸机启动代码不经过 atexit（自定义 exit 直接
 * semihost 退出），在调 d2c_platform_exit 前显式调用本函数驱动异步泵。 */
void d2c_async_drain(void) { d2c_on_exit(); }
static void d2c_arm_exit(void) {
    if (g_exit_armed) return;
    g_exit_armed = 1;
    atexit(d2c_on_exit);
}
void d2c_enqueue_micro(void (*fn)(void*), void* arg, size_t arg_bytes) {
    D2CTask t = {fn, arg, arg_bytes, arg_bytes > 0};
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
    for (int i = 1; i < g_delay_n; i++) if (g_delay[i].due < g_delay[best].due) best = i;
    D2C_Delay task = g_delay[best];
    memmove(&g_delay[best], &g_delay[best + 1], (size_t)(g_delay_n - best - 1) * sizeof(D2C_Delay));
    g_delay_n--;
    if (g_tick < task.due) g_tick = task.due;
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
    D2CTask t = {d2c_fiber_enter_task, f, 0, 0};
    d2c_task_push(t);
}
static void d2c_run_catch(Promise* source, AnyGC* callback, Promise* next) {
    if (source == NULL || next == NULL) return;
    if (!source->failed) { promise_complete(next, dval_box(source->value)); return; }
    DFn* fn = (DFn*)callback;
    if (fn == NULL || fn->fnPtr == NULL) { promise_fail(next, source->errorObj); return; }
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
Promise* promise_catch_error(Promise* source, void* callback) {
    if (source == NULL || callback == NULL) return source;
    if (!source->done && !source->failed) {
        Promise* next = promise_new();
        d2c_listen_catch(source, (AnyGC*)callback, next);
        return next;
    }
    if (!source->failed) return source;
    Promise* next = promise_new();
    d2c_run_catch(source, (AnyGC*)callback, next);
    return next;
}
static void d2c_run_then(void* vp) {
    D2CListen* w = (D2CListen*)vp;
    if (w->next != NULL) { d2c_run_catch(w->p, w->cb, w->next); return; }
    if (w->p == NULL || w->p->failed || w->cb == NULL) return;
    DFn* fn = (DFn*)w->cb;
    if (fn->fnPtr != NULL) ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)((AnyGC*)fn, dval_box(w->p->value));
}
static void d2c_promise_ready(Promise* p) {
    int kept = 0;
    for (int i = 0; i < g_listen_n; i++) {
        D2CListen w = g_listen[i];
        if (w.p != p) { g_listen[kept++] = w; continue; }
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
    D2CListen w = {p, NULL, NULL, f};
    d2c_listen_add(w);
}
static void d2c_listen_catch(Promise* src, AnyGC* cb, Promise* next) {
    D2CListen w = {src, cb, next, NULL};
    d2c_listen_add(w);
    d2c_arm_exit();
}
Promise* _promise_then_call(AnyGC* promise, AnyGC* onValue) {
    Promise* src = (Promise*)promise;
    if (src == NULL) return NULL;
    if (!src->done && !src->failed) {
        if (onValue != NULL) {
            D2CListen w = {src, onValue, NULL, NULL};
            d2c_listen_add(w);
            d2c_arm_exit();
        }
        return src;
    }
    if (src->failed) {
        Promise* n = promise_new();
        n->failed = n->done = 1;
        n->error = src->error;
        n->errorObj = src->errorObj;
        return n;
    }
    if (onValue == NULL || ((DFn*)onValue)->fnPtr == NULL) return src;
    AnyGC* result = ((AnyGC*(*)(AnyGC*, AnyGC*))((DFn*)onValue)->fnPtr)(onValue, dval_box(src->value));
    if (result != NULL && result->classInfo == &Promise_info) return (Promise*)result;
    return promise_resolved_impl(result);
}
AnyGC* stream_to_list_promise(AnyGC* stream) {
    if (stream != NULL && stream->classInfo == &Promise_info) return stream;
    return (AnyGC*)promise_resolved_impl(stream);
}

/* ── 纤程栈切换（arm64 / x86_64 / Cortex-M） ── */
#if defined(__aarch64__)
__attribute__((naked)) D2C_NO_ASAN
static void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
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
static void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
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
static void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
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
D2C_NO_ASAN static void d2c_call_on_stack(void* top, void (*fn)(void*), void* arg) {
    (void)top;
    fn(arg);
}
#endif

static void d2c_save_pins(D2CFiber* f) {
    int n = d2c_pin_n - f->pin_base;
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
    if (f->caller_bottom != NULL) __sanitizer_start_switch_fiber(NULL, f->caller_bottom, f->caller_size);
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
    return (g_fiber != NULL && g_fiber->promise != NULL) ? g_fiber->promise : promise_new();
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
    if (f->caller_bottom != NULL) __sanitizer_start_switch_fiber(&f->asan_fake, f->caller_bottom, f->caller_size);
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
    if (p == NULL) dart_throw_kind(DART_EX_STATE, string_lit("sm_await: null promise"));
    if (p->base.classInfo != &Promise_info) return unbox_val((AnyGC*)p);
    if (!p->done && !p->failed) {
        if (g_fiber != NULL) d2c_suspend_for(p);
        else d2c_pump(p);
    }
    if (p->failed) d2c_throw_error(p->errorObj);
    if (p->done) return p->value;
    dart_throw_kind(DART_EX_STATE, string_lit("sm_await: not completed"));
}

static void d2c_mark_scheduler(int flag) {
    d2c_mark_conservative(g_scan_p, g_scan_n, flag);
    for (int i = 0; i < g_delay_n; i++) {
        d2c_mark_child(g_delay[i].fn, flag);
        d2c_mark_child(g_delay[i].complete, flag);
    }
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
        if (f != g_fiber && f->stack != NULL) __asan_unpoison_memory_region(f->stack, f->stack_size);
#endif
        d2c_mark_conservative(f->stack, f->stack_size, flag);
        for (int i = 0; i < f->saved_n; i++) d2c_mark_child(f->saved_vals[i], flag);
    }
}

/* ── 泛型实例的类型参数名表 ── */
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
        if (g_types[i].obj == obj && index < g_types[i].n)
            return g_types[i].name[index] != NULL ? g_types[i].name[index] : "";
    }
    return "";
}
static void d2c_forget_types(AnyGC* obj) {
    int kept = 0;
    for (int i = 0; i < g_types_n; i++) if (g_types[i].obj != obj) g_types[kept++] = g_types[i];
    g_types_n = kept;
}
const char* d2c_type_apply(const char* raw, int n, const char* const* args) {
    const char* base = raw != NULL ? raw : "";
    size_t len = strlen(base) + 2;
    for (int i = 0; i < n; i++) len += strlen(args != NULL && args[i] != NULL ? args[i] : "") + 2;
    char* buf = (char*)d2c_xalloc(len + 1);
    size_t k = 0;
    while (*base) buf[k++] = *base++;
    buf[k++] = '<';
    for (int i = 0; i < n; i++) {
        if (i) { buf[k++] = ','; buf[k++] = ' '; }
        const char* a = args != NULL && args[i] != NULL ? args[i] : "";
        while (*a) buf[k++] = *a++;
    }
    buf[k++] = '>';
    String interned = dstr_intern(buf, k);
    d2c_free(buf);
    return string_chars(interned);
}
