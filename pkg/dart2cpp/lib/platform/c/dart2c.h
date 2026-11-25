/* ============================================================================
 * dart2c.h — Dart → C 运行时
 *
 * 生成的 C 只包含这一份头文件。对象模型与 C++ 后端一致：
 *   对象首成员是 AnyGC，虚调用走 ClassInfo 函数指针，没有 C++ 虚表。
 * 与 C++ 后端的差别：
 *   - 字符串是进程内驻留池里的值句柄（拷贝不分配、没有析构）
 *   - 堆是非移动的 malloc + 标记清除，只在 gc_collect() 时回收
 *   - 精确根用 D2C_PIN，靠编译器 cleanup 属性在作用域结束时摘除
 *     （clang / gcc；ISO C 没有析构函数）
 * ========================================================================== */

#ifndef DART2C_H
#define DART2C_H

#include <setjmp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifdef __cplusplus
#define D2C_NORETURN [[noreturn]]
#else
#define D2C_NORETURN _Noreturn
#endif

/* ── 平台接口 ──
 * 运行库只通过这六个函数接触操作系统。dart2c.c 默认用 libc 实现；
 * 嵌入式工程编译 dart2c.c 时定义 D2C_PLATFORM_CUSTOM，自己提供这六个函数
 * （例如接到 RTOS 堆、UART、RTC）。其余只用到 string.h / snprintf / strtod。 */
void* d2c_malloc(size_t n);
void* d2c_realloc(void* p, size_t n);
void d2c_free(void* p);
/* stream: 1 = 标准输出（print），2 = 诊断输出（未捕获异常、GC 报告）。 */
void d2c_platform_write(int stream, const char* s, size_t n);
/* 墙钟微秒（DateTime.now）。没有 RTC 时返回单调计数也可以。 */
int64_t d2c_platform_time_us(void);
D2C_NORETURN void d2c_platform_exit(int code);

typedef struct ClassInfo ClassInfo;
typedef struct DStr string;
typedef struct InheritNode InheritNode;
typedef struct AnyGC AnyGC;
typedef struct DStrEntry DStrEntry;

struct InheritNode {
    const ClassInfo* info;
    const InheritNode* next;
};

struct AnyGC {
    int gcFlag;
    const ClassInfo* classInfo;
};
typedef AnyGC Iterator;

/* 前缀字段顺序固定。List/Map/Set 的 ClassInfo 用同一组宏展开，
 * 这样 ((ListClassInfo*)ci)->get_length 和 GC 走 ClassInfo* 的偏移一致。 */
#define D2C_CI_CORE \
    uint64_t typeId; \
    const char* typeName; \
    const ClassInfo* parent; \
    void (*destroy)(AnyGC*); \
    const InheritNode* inherits; \
    void (*gcMark)(AnyGC*, int); \
    int64_t (*get_length)(AnyGC*); \
    bool (*get_isEmpty)(AnyGC*); \
    bool (*get_isNotEmpty)(AnyGC*); \
    string (*toString)(AnyGC*); \
    bool (*contains)(AnyGC*, AnyGC*); \
    AnyGC* (*get_iterator)(AnyGC*)

struct ClassInfo {
    D2C_CI_CORE;
};

/* 任意以 AnyGC 为首成员的对象，取它的 ClassInfo。 */
#define D2C_CI(obj) (((AnyGC*)(void*)(obj))->classInfo)

/* ── 字符串：值句柄，内容在驻留池里 ── */
struct DStrEntry {
    char* data;
    size_t length;
};

struct DStr {
    DStrEntry* entry; /* NULL 表示空串 */
};

string dstr_lit(const char* s);
string dstr_concat2_impl(string a, string b);
string dstr_concat3_impl(string a, string b, string c);
string dstr_concat_n(int n, const string* parts);
string dstr_id(string s);
const char* dstr_chars(string s);

/* 虚表返回 AnyGC* 时，把 string 装箱 / 拆箱。 */
AnyGC* _box_str_impl(string s);
string dstr_unbox_impl(const void* p);

void dart_print_str(string s);

/* ── 堆 ── */
void* gc_alloc(size_t size, const ClassInfo* ci);
void* gc_allocate_global(void* obj);

/* 与 platform/cpp/dart2cpp_native_abi.h 的布局和 kind 编号一致，原生库两边通用。
   C 版参数里的数组槽 ptr 指向 DList（元素用 DVal 存），返回槽 ptr 指向对应标量数组。 */
typedef struct dart2cpp_slot {
    int32_t kind;
    int32_t count;
    int64_t i;
    double d;
    void* ptr;
} dart2cpp_slot;

enum {
    D2C_KIND_INT = 1,
    D2C_KIND_DOUBLE = 2,
    D2C_KIND_BOOL = 3,
    D2C_KIND_BYTES = 4,
    D2C_KIND_TEXT = 5,
    D2C_KIND_INT_ARRAY = 6,
    D2C_KIND_DOUBLE_ARRAY = 7,
    D2C_KIND_BOOL_ARRAY = 8
};

/* 宿主（固件）提供的原生符号表。没有动态加载：NativeLibrary('x') 打开的是
   注册时 library 名出现在路径里的那一组符号。 */
typedef void (*dart2cpp_host_fn)(const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out);
typedef struct dart2cpp_host_symbol {
    const char* library;
    const char* name;
    dart2cpp_host_fn fn;
} dart2cpp_host_symbol;
/* 表必须在程序运行期间一直有效；可多次调用，按注册顺序查找。 */
void dart2cpp_register_host_symbols(const dart2cpp_host_symbol* table, int count);
/* 弱符号钩子：第一次打开原生库前调用一次，宿主可在这里注册符号表。 */
void dart2cpp_host_init(void);

typedef struct StringBox {
    AnyGC base;
    string value;
} StringBox;

typedef struct Duration {
    AnyGC base;
    int64_t micros;
} Duration;

typedef struct StringBuffer {
    AnyGC base;
    char* data;
    int length;
    string _buf;
} StringBuffer;
extern const ClassInfo StringBuffer_classInfo;
StringBuffer* StringBuffer_init(StringBuffer* self);

extern AnyGC* _async_error;
void gc_destroy_free(AnyGC* obj);
void d2c_mark_child(void* obj, int flag);
void gc_collect(void);
int gc_report_alive(const char* label);

/* 精确根。var 必须是对象指针局部变量。 */
void* d2c_pin_slot(void* slot);
void d2c_unpin_cleanup(void* slot_ptr);

#define D2C_PIN(var) \
    void* d2c_pin_##var __attribute__((cleanup(d2c_unpin_cleanup))) = \
        d2c_pin_slot((void*)&(var))

/* 没有 try 帧时直接终止进程。 */
D2C_NORETURN void dart_throw_state(const char* msg);

enum {
    DART_EX_NONE = 0,
    DART_EX_STATE = 1,
    DART_EX_ARGUMENT = 2,
    DART_EX_RANGE = 3,
    DART_EX_FORMAT = 4,
    DART_EX_GENERIC = 5
};

typedef struct DExFrame DExFrame;
/* longjmp 跳过 cleanup 属性，抛出时按 pins 截断 pin 栈，免得留下悬空槽。 */
struct DExFrame {
    jmp_buf buf;
    DExFrame* prev;
    int pins;
};
int d2c_pin_depth(void);
/* entry 为 NULL 即 Dart 的 null String，"" 是长度为 0 的真实条目。 */
string dstr_null(void);
bool dstr_is_null(string s);
D2C_NORETURN void dart_throw_obj(AnyGC* obj);
AnyGC* d2c_list_copy(AnyGC* iterable);
AnyGC* d2c_ex_object(void);
/* catch 体里的 rethrow 抛出进入该 catch 时的异常，而不是之后嵌套抛出的异常。 */
D2C_NORETURN void d2c_rethrow_saved(int kind, string msg, AnyGC* obj);
/* 异步错误：当前异常转成对象（存进 Promise），await 时按原 kind / 原对象重新抛出。 */
AnyGC* d2c_ex_capture(void);
D2C_NORETURN void d2c_throw_error(AnyGC* error);
/* int?/double? 不装箱：null 用哨兵表示。INT64_MIN 与 null 不可区分，是已知取舍。 */
#define D2C_NULL_I64 INT64_MIN
/* Dart 的 % 结果总是非负；整数除零抛 IntegerDivisionByZeroException。 */
int64_t d2c_mod_i64(int64_t a, int64_t b);
double d2c_mod_f64(double a, double b);
double d2c_null_f64(void);
bool d2c_isnull_f64(double x);
#define d2c_isnull_i64(x) ((int64_t)(x) == D2C_NULL_I64)
void d2c_keep(void* addr);

extern int g_ex_kind;
extern string g_ex_msg;
extern DExFrame* g_ex_frame;

D2C_NORETURN void dart_throw_kind(int kind, string msg);
D2C_NORETURN void dart_rethrow(void);
/* 当前异常的 toString()：按 kind 补 Dart 的前缀（"Bad state: " 等）。 */
string d2c_ex_text(void);
#define D2C_UNREACHABLE() dart_throw_kind(DART_EX_STATE, dstr_lit("unreachable"))
uint64_t dart2cpp_type_id(const char* s);
string d2c_trace_get(void);
void d2c_trace_set(string s);

/* ── 带标签的值。泛型字段和集合元素都用它，避免 C++ 模板。 ── */
typedef struct DVal {
    uint8_t kind; /* 0 null, 1 i64, 2 f64, 3 bool, 4 string, 5 object */
    union {
        int64_t i64;
        double f64;
        bool b;
        string str;
        AnyGC* obj;
    } as;
} DVal;

DVal dval_null(void);
DVal dval_i64(int64_t v);
DVal dval_f64(double v);
DVal dval_bool(bool v);
DVal dval_str_impl(string v);
DVal dval_obj(AnyGC* v);
DVal dval_id(DVal v);
DVal dval_from_int(int v);
DVal dval_from_ptr(void* p);
int64_t dval_as_i64(DVal v);
double dval_as_f64(DVal v);
bool dval_as_bool(DVal v);
string dval_as_str(DVal v);
AnyGC* dval_as_obj(DVal v);
void d2c_mark_dval(DVal v, int flag);
AnyGC* dval_box(DVal v);
AnyGC* _box_any_ptr(void* p);
AnyGC* _box_from_int(int v);
AnyGC* _box_i64_impl(int64_t v);
AnyGC* _box_f64_impl(double v);
AnyGC* _box_bool_impl(bool v);
int64_t d2c_unbox_i64_impl(const void* p);
double d2c_unbox_f64_impl(const void* p);
bool d2c_unbox_bool_impl(const void* p);
AnyGC* _box_bool_int(int v);
static inline int64_t d2c_id_i64(int64_t v) { return v; }
static inline int64_t d2c_i64_from_int(int v) { return v; }
static inline int64_t d2c_i64_from_f64(double v) { return (int64_t)v; }
static inline int64_t d2c_i64_from_bool(bool v) { return v ? 1 : 0; }
static inline int64_t d2c_i64_from_str(string s) {
    const char* p = dstr_chars(s);
    return p ? (int64_t)strtoll(p, NULL, 10) : 0;
}
static inline double d2c_id_f64(double v) { return v; }
static inline double d2c_f64_from_i64(int64_t v) { return (double)v; }
static inline double d2c_f64_from_str(string s) {
    const char* p = dstr_chars(s);
    return p ? strtod(p, NULL) : 0;
}
static inline bool d2c_id_bool(bool v) { return v; }
static inline bool d2c_bool_from_i64(int64_t v) { return v != 0; }
static inline bool d2c_bool_from_str(string s) {
    const char* p = dstr_chars(s);
    return p != NULL && p[0] != '\0';
}
static inline int64_t d2c_max_i64(int64_t a, int64_t b) { return a > b ? a : b; }
static inline int64_t d2c_min_i64(int64_t a, int64_t b) { return a < b ? a : b; }
static inline double d2c_max_f64(double a, double b) { return a > b ? a : b; }
static inline double d2c_min_f64(double a, double b) { return a < b ? a : b; }

typedef struct IntBox {
    AnyGC base;
    int64_t value;
} IntBox;
typedef struct DoubleBox {
    AnyGC base;
    double value;
} DoubleBox;
typedef struct BoolBox {
    AnyGC base;
    bool value;
} BoolBox;
IntBox* int_box_new(int64_t v);
DoubleBox* double_box_new(double v);
BoolBox* bool_box_new(bool v);

/* ── 集合。元素是 DVal，一种布局覆盖 List/Set/Map 的全部特化。 ── */
typedef struct DArray DArray;
typedef struct DList DList;
typedef struct DSet DSet;
typedef struct DMap DMap;
typedef struct DMapEntry DMapEntry;

struct DArray {
    AnyGC base;
    DVal* items;
    int length;
    int capacity;
    DArray* _data;
    DVal* _storage;
};

struct DList {
    AnyGC base;
    DArray* data;
    DArray* _data;
};

struct DSet {
    AnyGC base;
    DArray* data;
    DArray* _data;
};

struct DMapEntry {
    AnyGC base;
    DVal key;
    DVal value;
};

struct DMap {
    AnyGC base;
    DArray* keys;
    DArray* values;
    int* slots;
    int slotCap;
    int slotLive;
};

typedef struct ListClassInfo {
    D2C_CI_CORE;
    AnyGC* (*get_first)(AnyGC*);
    AnyGC* (*get_last)(AnyGC*);
    void (*add)(AnyGC*, AnyGC*);
    AnyGC* (*removeAt)(AnyGC*, AnyGC*);
    bool (*remove)(AnyGC*, AnyGC*);
    int64_t (*indexOf)(AnyGC*, AnyGC*, AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*where)(AnyGC*, AnyGC*);
    AnyGC* (*map)(AnyGC*, AnyGC*);
    AnyGC* (*reduce)(AnyGC*, AnyGC*);
    AnyGC* (*toList)(AnyGC*);
    AnyGC* (*toSet)(AnyGC*);
    AnyGC* (*plus)(AnyGC*, AnyGC*);
    void (*clear)(AnyGC*);
    AnyGC* (*elementAt)(AnyGC*, AnyGC*);
    AnyGC* (*join)(AnyGC*, AnyGC*);
    AnyGC* (*sublist)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*getRange)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*take)(AnyGC*, AnyGC*);
    AnyGC* (*skip)(AnyGC*, AnyGC*);
    bool (*any_)(AnyGC*, AnyGC*);
    bool (*every_)(AnyGC*, AnyGC*);
    void (*insert)(AnyGC*, AnyGC*, AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    void (*sort)(AnyGC*, AnyGC*);
    AnyGC* (*fold)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*expand)(AnyGC*, AnyGC*);
    AnyGC* (*cast_)(AnyGC*);
    AnyGC* (*whereType)(AnyGC*);
    AnyGC* (*followedBy)(AnyGC*, AnyGC*);
    AnyGC* (*asMap)(AnyGC*);
    AnyGC* (*get_reversed)(AnyGC*);
    AnyGC* (*get_single)(AnyGC*);
    AnyGC* (*removeLast)(AnyGC*);
    void (*removeWhere)(AnyGC*, AnyGC*);
    void (*retainWhere)(AnyGC*, AnyGC*);
    void (*removeRange)(AnyGC*, AnyGC*, AnyGC*);
    void (*fillRange)(AnyGC*, AnyGC*, AnyGC*, AnyGC*);
    int64_t (*indexWhere)(AnyGC*, AnyGC*, AnyGC*);
    int64_t (*lastIndexWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*firstWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*lastWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*singleWhere)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*takeWhile)(AnyGC*, AnyGC*);
    AnyGC* (*skipWhile)(AnyGC*, AnyGC*);
} ListClassInfo;

typedef struct SetClassInfo {
    D2C_CI_CORE;
    AnyGC* (*get_first)(AnyGC*);
    AnyGC* (*get_last)(AnyGC*);
    AnyGC* (*get_single)(AnyGC*);
    bool (*add)(AnyGC*, AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    bool (*remove)(AnyGC*, AnyGC*);
    bool (*containsAll)(AnyGC*, AnyGC*);
    void (*clear)(AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*where)(AnyGC*, AnyGC*);
    AnyGC* (*unionSet)(AnyGC*, AnyGC*);
    AnyGC* (*intersection)(AnyGC*, AnyGC*);
    AnyGC* (*difference)(AnyGC*, AnyGC*);
    AnyGC* (*toList)(AnyGC*);
    AnyGC* (*lookup)(AnyGC*, AnyGC*);
    void (*removeWhere)(AnyGC*, AnyGC*);
    void (*retainWhere)(AnyGC*, AnyGC*);
    bool (*any_)(AnyGC*, AnyGC*);
    bool (*every_)(AnyGC*, AnyGC*);
} SetClassInfo;

typedef struct MapClassInfo {
    D2C_CI_CORE;
    bool (*containsKey)(AnyGC*, AnyGC*);
    bool (*containsValue)(AnyGC*, AnyGC*);
    AnyGC* (*remove)(AnyGC*, AnyGC*);
    void (*forEach)(AnyGC*, AnyGC*);
    AnyGC* (*get_keys)(AnyGC*);
    AnyGC* (*get_values)(AnyGC*);
    void (*clear)(AnyGC*);
    void (*addAll)(AnyGC*, AnyGC*);
    AnyGC* (*putIfAbsent)(AnyGC*, AnyGC*, AnyGC*);
    AnyGC* (*get_entries)(AnyGC*);
    AnyGC* (*map)(AnyGC*, AnyGC*);
} MapClassInfo;

/* 存储用的通用函数指针类型；调用前强转成实际签名。ISO C 不允许 void* 与函数指针互转。 */
typedef void (*D2CFnPtr)(void);
typedef struct DFn {
    AnyGC base;
    D2CFnPtr fnPtr;
} DFn;
typedef DFn TypeFunctionN;
typedef DFn TypeFunction0;
typedef DFn TypeFunction1;
typedef DFn TypeFunction2;
typedef DFn TypeFunction3;

string d2c_runtime_type(AnyGC* p);
string d2c_obj_to_string(void* p);

DList* dlist_new(void);
DList* dlist_of(int n, const DVal* items);
DList* dlist_of_str(int n, const string* items);
int dlist_length(const DList* xs);
string dlist_get_str(const DList* xs, int i);
int64_t dlist_at_i64(const DList* xs, int i);
double dlist_at_f64(const DList* xs, int i);
bool dlist_at_bool(const DList* xs, int i);
AnyGC* dlist_at_obj(const DList* xs, int i);
int dcoll_length(const AnyGC* obj);
void dlist_push_val(DList* xs, DVal v);
void dlist_clear(DList* xs);

DSet* dset_new(void);
DMap* dmap_new(void);
DMapEntry* dmap_entry(DVal key, DVal value);
DMap* dmap_of(int n, AnyGC** entries);
/* kv 为 2n 个交替的键、值；用于常量集合字面量。 */
DMap* dmap_of_kv(int n, const DVal* kv);
DSet* dset_of(int n, const DVal* items);
DVal dmap_get_v(DMap* map, DVal key);
int64_t dmap_get_i64_v(DMap* map, DVal key);
double dmap_get_f64_v(DMap* map, DVal key);
bool dmap_get_bool_v(DMap* map, DVal key);
string dmap_get_str_v(DMap* map, DVal key);
AnyGC* dmap_get_obj_v(DMap* map, DVal key);
bool dmap_missing_v(DMap* map, DVal key);
void dmap_set_v(DMap* map, DVal key, DVal value);
void dmap_put_i64_impl(DMap* map, string key, int64_t value);
void dmap_put_val_impl(DMap* map, string key, DVal value);

/* 生成代码在降型之后仍可能叫这些名字。 */
int64_t list_at(DList* xs, int64_t i);
DList* list_filled(int64_t n, int64_t value);
void list_put(DList* xs, int64_t index, int64_t value);
DVal dlist_at_val(const DList* xs, int i);
void dlist_put_f64(DList* xs, int64_t index, double value);
void dlist_put_bool(DList* xs, int64_t index, bool value);
void dlist_put_str(DList* xs, int64_t index, string value);
void dlist_put_obj(DList* xs, int64_t index, AnyGC* value);
void dlist_put_val(DList* xs, int64_t index, DVal value);
int64_t map_at(DMap* map, string key);
void map_put(DMap* map, string key, int64_t value);
bool map_at_is_null(DMap* map, string key);

typedef struct Promise {
    AnyGC base;
    int done;
    DVal value;
    int failed;
    string error;
    AnyGC* errorObj;
} Promise;
Promise* promise_new(void);
void promise_complete(Promise* p, AnyGC* value);
void promise_completeException(Promise* p, AnyGC* error);
bool promise_isCompleted(Promise* p);
bool promise_isPending(Promise* p);
bool promise_isError(Promise* p);
DVal promise_typedResult(Promise* p);
Promise* promise_delayed(int64_t ticks, AnyGC* computation);
void promise_addKeepAlive(Promise* p, AnyGC* keep);
Promise* promise_catchError(Promise* source, void* callback);
DVal sm_await(Promise* p);

typedef struct GlobalScheduler {
    AnyGC base;
    int64_t _currentTick;
} GlobalScheduler;
GlobalScheduler* GlobalScheduler_instance(void);
GlobalScheduler* GlobalScheduler_new__(GlobalScheduler* this_);
void GlobalScheduler_registerActivePromise(GlobalScheduler* this_, Promise* promise);
void GlobalScheduler_registerDelayedTask(GlobalScheduler* this_, int64_t delayTicks, DFn* callback);
void GlobalScheduler_tick(GlobalScheduler* this_);
bool GlobalScheduler_get_hasActiveTasks(GlobalScheduler* this_);
void GlobalScheduler_reset(GlobalScheduler* this_);

string double_toStringAsFixed(double value, int64_t fracDigits);
string double_toStringAsPrecision(double value, int64_t precision);
string double_toStringAsExponential(double value, int64_t fracDigits);
string int_toRadixString(int64_t value, int64_t radix);
string string_fromCharCode(int64_t code);
int64_t string_toInt(string s);
double string_toDouble(string s);

bool dstr_eq_impl(string a, string b);
bool dstr_empty(string s);
int64_t dstr_len(string s);
int64_t d2c_compare_dval(DVal a, DVal b);
int64_t dstr_find(string s, string sub);
string dstr_substr(string s, int64_t start);
string dstr_substr2(string s, int64_t start, int64_t len);
int dstr_at(string s, int64_t i);
string dstr_from_char(int c);
string dstr_from_buf(const char* p, size_t n);
string dstr_from_dval(DVal v);
string dstr_from_i64(int64_t v);
string dstr_from_int(int v);
string dstr_from_f64(double v);
string dstr_from_bool(bool v);
string dstr_from_cstr(const char* s);
string dstr_from_ptr(void* p);
string string_toUpper_impl(string s);
string string_toLower_impl(string s);
string string_replaceFirst_impl(string s, string from, string to, int64_t start);
string string_replaceRange_impl(string s, int64_t start, int64_t end, string repl);
string string_pad_impl(string s, int64_t width, string pad, int left);
string string_trimLeft_impl(string s);
string string_trimRight_impl(string s);
int64_t string_lastIndexOf_impl(string s, string pat, int64_t from);
int64_t string_codeUnitAt_impl(string s, int64_t index);
typedef struct RegExp {
    AnyGC base;
    string pattern;
    bool multiLine;
    bool caseSensitive;
    bool unicode;
    bool dotAll;
} RegExp;
RegExp* dregexp_new(string pattern, bool multiLine, bool caseSensitive, bool unicode, bool dotAll);
string string_replaceAll_str(string s, string from, string to);
string string_replaceAll_re(string s, RegExp* re, string to);
DList* string_split_str(string s, string sep);
DList* string_split_re(string s, RegExp* re);
void string_buffer_write(StringBuffer* b, string s);

void dart_print_i64(int64_t v);
void dart_print_int(int v);
void dart_print_f64(double v);
void dart_print_bool(bool v);
void dart_print_dval(DVal v);
void dart_print_ptr(void* p);
void dart_print_cstr(const char* s);

typedef struct DateTime {
    AnyGC base;
    int64_t micros;
} DateTime;

/* Dart 3 record：count 个字段，前 npos 个为位置字段，其余按 names（静态 "a,b"）命名。 */
typedef struct TupleBox {
    AnyGC base;
    int count;
    int npos;
    const char* names;
    DVal* items;
} TupleBox;
AnyGC* d2c_record_new(int count, int npos, const char* names, const DVal* items);
DVal d2c_record_at(const void* record, int index);
bool d2c_record_eq(const void* a, const void* b);

typedef struct std_vector {
    void* data;
    int count;
} std_vector;
void std_vector_resize(std_vector* v, int n);
void std_vector_assign(std_vector* v, const void* begin, const void* end);
int std_vector_size(const std_vector* v);
bool std_vector_empty(const std_vector* v);
void* std_vector_data(std_vector* v);

typedef struct DartExceptionValue {
    int kind;
    string message;
} DartExceptionValue;
typedef struct DartExceptionBox {
    AnyGC base;
    DartExceptionValue value;
} DartExceptionBox;
#define DartException_Kind_StateError DART_EX_STATE
bool dart_is_obj(const void* p);
bool dart_is_dval(DVal v);
static inline bool dart_is_true_i64(int64_t v) { (void)v; return true; }
static inline bool dart_is_true_int(int v) { (void)v; return true; }
static inline bool dart_is_true_f64(double v) { (void)v; return true; }
static inline bool dart_is_true_bool(bool v) { (void)v; return true; }
static inline bool dart_is_true_str(string v) { (void)v; return true; }
static inline bool dart_isNull_ptr(const void* p) { return p == NULL; }
static inline bool dart_isNull_dval(DVal v) { return v.kind == 0; }
static inline bool dart_isNull_false_i64(int64_t v) { (void)v; return false; }
static inline bool dart_isNull_false_int(int v) { (void)v; return false; }
static inline bool dart_isNull_false_f64(double v) { (void)v; return false; }
static inline bool dart_isNull_false_bool(bool v) { (void)v; return false; }
static inline bool dart_isNull_false_str(string v) { (void)v; return false; }
AnyGC* d2c_dyn_index(AnyGC* obj, AnyGC* key);
void d2c_dyn_set_index(AnyGC* obj, AnyGC* key, AnyGC* value);

int64_t dart2cppHostLoadLibrary(string name);
int64_t dart2cppHostLoadedCount(void);
int64_t dart2cppHostLookup(int64_t handle, string symbol);
void dart2cppHostCall(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out);

Promise* Promise_resolved_impl(AnyGC* value);
DList* list_generated(int64_t count, AnyGC* gen);
bool iterator_moveNext(AnyGC* it);
AnyGC* iterator_current(AnyGC* it);
const ClassInfo* _ifaceAdapter(AnyGC* obj, const ClassInfo* iface);

/* `x is T`：用户类型走 ClassInfo 链；内建类型按 C 静态类型 / DVal 种类 / 装箱判断。 */
enum {
    D2C_IS_INT = 1, D2C_IS_DOUBLE, D2C_IS_BOOL, D2C_IS_STRING, D2C_IS_NUM,
    D2C_IS_LIST, D2C_IS_SET, D2C_IS_MAP
};
bool d2c_ci_is(const ClassInfo* ci, const ClassInfo* target);
bool d2c_is_class_ptr(const void* p, const ClassInfo* target, bool allow_null);
bool d2c_is_class_dval(DVal v, const ClassInfo* target, bool allow_null);
bool d2c_is_kind_ptr(const void* p, int kind, bool allow_null);
bool d2c_is_kind_dval(DVal v, int kind, bool allow_null);
static inline bool d2c_is_kind_i64(int64_t v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_INT || k == D2C_IS_NUM; }
static inline bool d2c_is_kind_int(int v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_INT || k == D2C_IS_NUM; }
static inline bool d2c_is_kind_f64(double v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_DOUBLE || k == D2C_IS_NUM; }
static inline bool d2c_is_kind_bool(bool v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_BOOL; }
static inline bool d2c_is_kind_str(string v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_STRING; }
static inline bool d2c_is_class_never_i64(int64_t v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_f64(double v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_bool(bool v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_str(string v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }

Promise* _PromiseThen_call(AnyGC* promise, AnyGC* onValue);
AnyGC* stream_to_list_promise(AnyGC* stream);
DateTime* DateTime_now(void);
string string_fromCharCodes(AnyGC* list);
void string_buffer_writeln(StringBuffer* sb, string value);
int64_t duration_ticks(int64_t ms);
Duration* Duration_milliseconds(int64_t ms);
DMap* fromEntries(AnyGC* entries);

typedef void* std_function;

extern const ClassInfo StringBox_classInfo;
StringBox* StringBox_init(StringBox* self, string v);

#ifdef __cplusplus
} /* 重载不能放在 extern "C" 里 */
#endif

#ifndef DART2C_INTERNAL

#ifdef __cplusplus

inline bool dart_is(DVal v) { return dart_is_dval(v); }
inline bool dart_is(decltype(nullptr)) { return false; }
inline bool dart_is(int64_t v) { return dart_is_true_i64(v); }
inline bool dart_is(int v) { return dart_is_true_int(v); }
inline bool dart_is(double v) { return dart_is_true_f64(v); }
inline bool dart_is(bool v) { return dart_is_true_bool(v); }
inline bool dart_is(string v) { return dart_is_true_str(v); }
template <class T>
inline bool dart_is(T* p) { return dart_is_obj(reinterpret_cast<AnyGC*>(p)); }

inline bool d2c_is_kind(DVal v, int k, bool n) { return d2c_is_kind_dval(v, k, n); }
inline bool d2c_is_kind(decltype(nullptr), int, bool n) { return n; }
inline bool d2c_is_kind(int64_t v, int k, bool n) { return d2c_is_kind_i64(v, k, n); }
inline bool d2c_is_kind(int v, int k, bool n) { return d2c_is_kind_int(v, k, n); }
inline bool d2c_is_kind(double v, int k, bool n) { return d2c_is_kind_f64(v, k, n); }
inline bool d2c_is_kind(bool v, int k, bool n) { return d2c_is_kind_bool(v, k, n); }
inline bool d2c_is_kind(string v, int k, bool n) { return d2c_is_kind_str(v, k, n); }
template <class T>
inline bool d2c_is_kind(T* p, int k, bool n) { return d2c_is_kind_ptr(p, k, n); }

inline bool d2c_is_class(DVal v, const ClassInfo* t, bool n) { return d2c_is_class_dval(v, t, n); }
inline bool d2c_is_class(decltype(nullptr), const ClassInfo*, bool n) { return n; }
inline bool d2c_is_class(int64_t v, const ClassInfo* t, bool n) { return d2c_is_class_never_i64(v, t, n); }
inline bool d2c_is_class(int v, const ClassInfo* t, bool n) { return d2c_is_class_never_i64(v, t, n); }
inline bool d2c_is_class(double v, const ClassInfo* t, bool n) { return d2c_is_class_never_f64(v, t, n); }
inline bool d2c_is_class(bool v, const ClassInfo* t, bool n) { return d2c_is_class_never_bool(v, t, n); }
inline bool d2c_is_class(string v, const ClassInfo* t, bool n) { return d2c_is_class_never_str(v, t, n); }
template <class T>
inline bool d2c_is_class(T* p, const ClassInfo* t, bool n) { return d2c_is_class_ptr(p, t, n); }

inline bool dart_isNull(decltype(nullptr)) { return true; }
inline bool dart_isNull(DVal v) { return dart_isNull_dval(v); }
inline bool dart_isNull(int64_t v) { return dart_isNull_false_i64(v); }
inline bool dart_isNull(int v) { return dart_isNull_false_int(v); }
inline bool dart_isNull(double v) { return dart_isNull_false_f64(v); }
inline bool dart_isNull(bool v) { return dart_isNull_false_bool(v); }
inline bool dart_isNull(string v) { return dart_isNull_false_str(v); }
template <class T>
inline bool dart_isNull(T* p) { return p == nullptr; }

inline DVal sm_await(AnyGC* p) { return sm_await(reinterpret_cast<Promise*>(p)); }
template <class T>
inline string string_fromCharCodes(T* p) {
    return string_fromCharCodes(reinterpret_cast<AnyGC*>(p));
}
template <class T>
inline Promise* promise_delayed(int64_t ticks, T* computation) {
    return promise_delayed(ticks, reinterpret_cast<AnyGC*>(computation));
}
template <class T>
inline DList* list_generated(int64_t count, T* gen) {
    return list_generated(count, reinterpret_cast<AnyGC*>(gen));
}
template <class T>
inline const ClassInfo* _ifaceAdapter(T* obj, const ClassInfo* iface) {
    return _ifaceAdapter(reinterpret_cast<AnyGC*>(obj), iface);
}
template <class P, class F>
inline Promise* _PromiseThen_call(P* promise, F* onValue) {
    return _PromiseThen_call(reinterpret_cast<AnyGC*>(promise), reinterpret_cast<AnyGC*>(onValue));
}
template <class T>
inline DMap* fromEntries(T* entries) {
    return fromEntries(reinterpret_cast<AnyGC*>(entries));
}
inline int std_vector_size(const string* s) {
    return s == nullptr ? 0 : (int)dstr_len(*s);
}
inline DVal sm_await(DFn* p) { return sm_await(reinterpret_cast<Promise*>(p)); }

inline int64_t std_abs(int64_t v) { return v < 0 ? -v : v; }
inline int64_t std_abs(int v) { return v < 0 ? -v : v; }
inline double std_abs(double v) { return v < 0 ? -v : v; }
inline double std_remainder(double a, double b) { return fmod(a, b); }
inline int64_t d2c_mod(int64_t a, int64_t b) { return d2c_mod_i64(a, b); }
inline int64_t d2c_mod(int a, int64_t b) { return d2c_mod_i64(a, b); }
inline int64_t d2c_mod(int64_t a, int b) { return d2c_mod_i64(a, b); }
inline int64_t d2c_mod(int a, int b) { return d2c_mod_i64(a, b); }
inline double d2c_mod(double a, double b) { return d2c_mod_f64(a, b); }
inline double d2c_mod(double a, int64_t b) { return d2c_mod_f64(a, (double)b); }
inline double d2c_mod(int64_t a, double b) { return d2c_mod_f64((double)a, b); }

inline string dstr_as(string s) { return dstr_id(s); }
inline string dstr_as(DVal v) { return dstr_from_dval(v); }
inline string dstr_as(int64_t v) { return dstr_from_i64(v); }
inline string dstr_as(int v) { return dstr_from_int(v); }
inline string dstr_as(double v) { return dstr_from_f64(v); }
inline string dstr_as(bool v) { return dstr_from_bool(v); }
inline string dstr_as(char* s) { return dstr_from_cstr(s); }
inline string dstr_as(const char* s) { return dstr_from_cstr(s); }
template <class T>
inline string dstr_as(T* p) { return dstr_from_ptr(reinterpret_cast<void*>(p)); }

inline DVal d2c_as_dval(DVal v) { return dval_id(v); }
inline DVal d2c_as_dval(string s) { return dval_str_impl(s); }
inline DVal d2c_as_dval(int64_t v) { return dval_i64(v); }
inline DVal d2c_as_dval(int v) { return dval_from_int(v); }
inline DVal d2c_as_dval(double v) { return dval_f64(v); }
inline DVal d2c_as_dval(bool v) { return dval_bool(v); }
template <class T>
inline DVal d2c_as_dval(T* p) { return dval_from_ptr(reinterpret_cast<void*>(p)); }

inline string d2c_to_string(string s) { return dstr_id(s); }
inline string d2c_to_string(DVal v) { return dstr_from_dval(v); }
template <class T>
inline string d2c_to_string(T* p) { return d2c_obj_to_string(reinterpret_cast<void*>(p)); }

template <class T>
inline DVal dval_str(T v) { return d2c_as_dval(v); }

inline void dart_print(string s) { dart_print_str(s); }
inline void dart_print(DVal v) { dart_print_dval(v); }
inline void dart_print(int64_t v) { dart_print_i64(v); }
inline void dart_print(int v) { dart_print_int(v); }
inline void dart_print(double v) { dart_print_f64(v); }
inline void dart_print(bool v) { dart_print_bool(v); }
inline void dart_print(char* s) { dart_print_cstr(s); }
inline void dart_print(const char* s) { dart_print_cstr(s); }
template <class T>
inline void dart_print(T* p) { dart_print_ptr(reinterpret_cast<void*>(p)); }

inline AnyGC* _box_any(DVal v) { return dval_box(v); }
inline AnyGC* _box_any(string s) { return _box_str_impl(s); }
inline AnyGC* _box_any(int64_t v) { return _box_i64_impl(v); }
inline AnyGC* _box_any(int v) { return _box_from_int(v); }
inline AnyGC* _box_any(double v) { return _box_f64_impl(v); }
inline AnyGC* _box_any(bool v) { return _box_bool_impl(v); }
inline AnyGC* _box_any(decltype(nullptr)) { return nullptr; }
template <class T>
inline AnyGC* _box_any(T* p) { return _box_any_ptr(reinterpret_cast<void*>(p)); }

inline AnyGC* _box_i64(int64_t v) { return _box_i64_impl(v); }
inline AnyGC* _box_i64(int v) { return _box_from_int(v); }
inline AnyGC* _box_i64(double v) { return _box_f64_impl(v); }
inline AnyGC* _box_i64(DVal v) { return dval_box(v); }
template <class T>
inline AnyGC* _box_i64(T* p) { return _box_any_ptr(reinterpret_cast<void*>(p)); }

inline AnyGC* _box_f64(double v) { return _box_f64_impl(v); }
inline AnyGC* _box_f64(int64_t v) { return _box_i64_impl(v); }
inline AnyGC* _box_f64(int v) { return _box_from_int(v); }
inline AnyGC* _box_f64(DVal v) { return dval_box(v); }
template <class T>
inline AnyGC* _box_f64(T* p) { return _box_any_ptr(reinterpret_cast<void*>(p)); }

inline AnyGC* _box_bool(bool v) { return _box_bool_impl(v); }
inline AnyGC* _box_bool(int64_t v) { return _box_i64_impl(v); }
inline AnyGC* _box_bool(DVal v) { return dval_box(v); }
template <class T>
inline AnyGC* _box_bool(T* p) { return _box_any_ptr(reinterpret_cast<void*>(p)); }

inline AnyGC* _box_str(string s) { return _box_str_impl(s); }
inline AnyGC* _box_str(DVal v) { return dval_box(v); }
inline AnyGC* _box_str(int64_t v) { return _box_i64_impl(v); }
inline AnyGC* _box_str(int v) { return _box_from_int(v); }
inline AnyGC* _box_str(double v) { return _box_f64_impl(v); }
inline AnyGC* _box_str(bool v) { return _box_bool_impl(v); }
template <class T>
inline AnyGC* _box_str(T* p) { return _box_any_ptr(reinterpret_cast<void*>(p)); }

inline string dstr_unbox(string s) { return dstr_id(s); }
inline string dstr_unbox(DVal v) { return dval_as_str(v); }
inline string dstr_unbox(int64_t v) { return dstr_from_i64(v); }
inline string dstr_unbox(int v) { return dstr_from_int(v); }
inline string dstr_unbox(double v) { return dstr_from_f64(v); }
inline string dstr_unbox(bool v) { return dstr_from_bool(v); }
template <class T>
inline string dstr_unbox(T* p) { return dstr_unbox_impl(reinterpret_cast<AnyGC*>(p)); }

inline int64_t d2c_unbox_i64(int64_t v) { return d2c_id_i64(v); }
inline int64_t d2c_unbox_i64(int v) { return d2c_i64_from_int(v); }
inline int64_t d2c_unbox_i64(double v) { return d2c_i64_from_f64(v); }
inline int64_t d2c_unbox_i64(bool v) { return d2c_i64_from_bool(v); }
inline int64_t d2c_unbox_i64(DVal v) { return dval_as_i64(v); }
inline int64_t d2c_unbox_i64(string s) { return d2c_i64_from_str(s); }
template <class T>
inline int64_t d2c_unbox_i64(T* p) { return d2c_unbox_i64_impl(reinterpret_cast<AnyGC*>(p)); }

inline double d2c_unbox_f64(double v) { return d2c_id_f64(v); }
inline double d2c_unbox_f64(int64_t v) { return d2c_f64_from_i64(v); }
inline double d2c_unbox_f64(int v) { return d2c_f64_from_i64(v); }
inline double d2c_unbox_f64(DVal v) { return dval_as_f64(v); }
inline double d2c_unbox_f64(string s) { return d2c_f64_from_str(s); }
template <class T>
inline double d2c_unbox_f64(T* p) { return d2c_unbox_f64_impl(reinterpret_cast<AnyGC*>(p)); }

inline bool d2c_unbox_bool(bool v) { return d2c_id_bool(v); }
inline bool d2c_unbox_bool(int64_t v) { return d2c_bool_from_i64(v); }
inline bool d2c_unbox_bool(int v) { return d2c_bool_from_i64(v); }
inline bool d2c_unbox_bool(DVal v) { return dval_as_bool(v); }
inline bool d2c_unbox_bool(string s) { return d2c_bool_from_str(s); }
template <class T>
inline bool d2c_unbox_bool(T* p) { return d2c_unbox_bool_impl(reinterpret_cast<AnyGC*>(p)); }

inline string string_replaceAll(string s, string from, string to) {
    return string_replaceAll_str(s, from, to);
}
inline string string_replaceAll(string s, RegExp* re, string to) {
    return string_replaceAll_re(s, re, to);
}
template <class T>
inline string string_replaceAll(string s, string from, T to) {
    return string_replaceAll_str(s, from, dstr_as(to));
}
template <class T>
inline string string_replaceAll(string s, RegExp* re, T to) {
    return string_replaceAll_re(s, re, dstr_as(to));
}

inline DList* string_split(string s, string sep) { return string_split_str(s, sep); }
inline DList* string_split(string s, RegExp* re) { return string_split_re(s, re); }

template <class T, class U>
inline T std_max(T a, U b) { T bb = (T)b; return a > bb ? a : bb; }
template <class T, class U>
inline T std_min(T a, U b) { T bb = (T)b; return a < bb ? a : bb; }

#else

#define dart_is(x) _D2C_DISPATCH(x, \
    DVal: dart_is_dval, \
    int64_t: dart_is_true_i64, \
    int: dart_is_true_int, \
    double: dart_is_true_f64, \
    bool: dart_is_true_bool, \
    string: dart_is_true_str, \
    default: dart_is_obj)
/* _Generic 的控制表达式不求值，x 只在实参位置求值一次。 */
#define d2c_is_kind(x, k, n) _Generic((x), \
    DVal: d2c_is_kind_dval, \
    int64_t: d2c_is_kind_i64, \
    int: d2c_is_kind_int, \
    double: d2c_is_kind_f64, \
    bool: d2c_is_kind_bool, \
    string: d2c_is_kind_str, \
    default: d2c_is_kind_ptr)((x), (k), (n))
#define d2c_is_class(x, t, n) _Generic((x), \
    DVal: d2c_is_class_dval, \
    int64_t: d2c_is_class_never_i64, \
    int: d2c_is_class_never_i64, \
    double: d2c_is_class_never_f64, \
    bool: d2c_is_class_never_bool, \
    string: d2c_is_class_never_str, \
    default: d2c_is_class_ptr)((x), (const ClassInfo*)(t), (n))
#define dart_isNull(x) _D2C_DISPATCH(x, \
    DVal: dart_isNull_dval, \
    int64_t: dart_isNull_false_i64, \
    int: dart_isNull_false_int, \
    double: dart_isNull_false_f64, \
    bool: dart_isNull_false_bool, \
    string: dart_isNull_false_str, \
    default: dart_isNull_ptr)
#define std_abs(x) ({ __auto_type _d2c_a = (x); \
    _Generic((_d2c_a), double: fabs, default: llabs)(_d2c_a); })
#define std_remainder(a, b) fmod((a), (b))
#define d2c_mod(a, b) ({ __auto_type _d2c_ma = (a); __auto_type _d2c_mb = (b); \
    _Generic((_d2c_ma + _d2c_mb), double: d2c_mod_f64, default: d2c_mod_i64)(_d2c_ma, _d2c_mb); })

/* 参数只求值一次，避免语句表达式里的标号被展开两份。 */
#define _D2C_DISPATCH(x, ...) \
    ({ __auto_type _d2c_v = (x); _Generic((_d2c_v), __VA_ARGS__)(_d2c_v); })

#define dstr_as(x) _D2C_DISPATCH(x, \
    string: dstr_id, \
    DVal: dstr_from_dval, \
    int64_t: dstr_from_i64, \
    int: dstr_from_int, \
    double: dstr_from_f64, \
    bool: dstr_from_bool, \
    char*: dstr_from_cstr, \
    const char*: dstr_from_cstr, \
    default: dstr_from_ptr)

#define d2c_as_dval(x) _D2C_DISPATCH(x, \
    DVal: dval_id, \
    string: dval_str_impl, \
    int64_t: dval_i64, \
    int: dval_from_int, \
    double: dval_f64, \
    bool: dval_bool, \
    default: dval_from_ptr)

#define d2c_to_string(x) _D2C_DISPATCH(x, \
    string: dstr_id, \
    DVal: dstr_from_dval, \
    default: d2c_obj_to_string)
#define dval_str(x) d2c_as_dval(x)
#define string_replaceAll(s, from, to) \
    ({ __auto_type _d2c_s = (s); __auto_type _d2c_from = (from); __auto_type _d2c_to = dstr_as(to); \
       _Generic((_d2c_from), string: string_replaceAll_str, RegExp*: string_replaceAll_re)(_d2c_s, _d2c_from, _d2c_to); })
#define string_split(s, sep) \
    ({ __auto_type _d2c_s = (s); __auto_type _d2c_sep = (sep); \
       _Generic((_d2c_sep), string: string_split_str, RegExp*: string_split_re)(_d2c_s, _d2c_sep); })

#define dart_print(x) _D2C_DISPATCH(x, \
    string: dart_print_str, \
    DVal: dart_print_dval, \
    int64_t: dart_print_i64, \
    int: dart_print_int, \
    double: dart_print_f64, \
    bool: dart_print_bool, \
    char*: dart_print_cstr, \
    const char*: dart_print_cstr, \
    default: dart_print_ptr)

#define _box_any(x) _D2C_DISPATCH(x, \
    DVal: dval_box, \
    string: _box_str_impl, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    bool: _box_bool_impl, \
    default: _box_any_ptr)

#define _box_i64(x) _D2C_DISPATCH(x, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_f64(x) _D2C_DISPATCH(x, \
    double: _box_f64_impl, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_bool(x) _D2C_DISPATCH(x, \
    bool: _box_bool_impl, \
    int: _box_bool_int, \
    int64_t: _box_i64_impl, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_str(x) _D2C_DISPATCH(x, \
    string: _box_str_impl, \
    DVal: dval_box, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    bool: _box_bool_impl, \
    default: _box_any_ptr)
#define dstr_unbox(x) _D2C_DISPATCH(x, \
    string: dstr_id, \
    DVal: dval_as_str, \
    int64_t: dstr_from_i64, \
    int: dstr_from_int, \
    double: dstr_from_f64, \
    bool: dstr_from_bool, \
    default: dstr_unbox_impl)
#define d2c_unbox_i64(x) _D2C_DISPATCH(x, \
    int64_t: d2c_id_i64, \
    int: d2c_i64_from_int, \
    double: d2c_i64_from_f64, \
    bool: d2c_i64_from_bool, \
    DVal: dval_as_i64, \
    string: d2c_i64_from_str, \
    default: d2c_unbox_i64_impl)
#define d2c_unbox_f64(x) _D2C_DISPATCH(x, \
    double: d2c_id_f64, \
    int64_t: d2c_f64_from_i64, \
    int: d2c_f64_from_i64, \
    DVal: dval_as_f64, \
    string: d2c_f64_from_str, \
    default: d2c_unbox_f64_impl)
#define d2c_unbox_bool(x) _D2C_DISPATCH(x, \
    bool: d2c_id_bool, \
    int64_t: d2c_bool_from_i64, \
    int: d2c_bool_from_i64, \
    DVal: dval_as_bool, \
    string: d2c_bool_from_str, \
    default: d2c_unbox_bool_impl)
/* 运行库形参是具体指针类型，生成代码传的是任意对象指针。C 里在调用处补转换；
 * 写成 `(name)(...)` 可绕开宏，生成代码自己定义同名函数时用这种写法。 */
#define sm_await(p) (sm_await)((Promise*)(void*)(p))
#define promise_delayed(t, c) (promise_delayed)((t), (AnyGC*)(void*)(c))
#define _PromiseThen_call(p, f) (_PromiseThen_call)((AnyGC*)(void*)(p), (AnyGC*)(void*)(f))
#define list_generated(n, g) (list_generated)((n), (AnyGC*)(void*)(g))
#define _ifaceAdapter(o, i) (_ifaceAdapter)((AnyGC*)(void*)(o), (i))
#define string_fromCharCodes(x) (string_fromCharCodes)((AnyGC*)(void*)(x))
#define fromEntries(x) (fromEntries)((AnyGC*)(void*)(x))
#define std_max(a, b) ({ __auto_type _d2c_a = (a); __auto_type _d2c_b = (b); \
    _Generic((_d2c_a), double: d2c_max_f64, default: d2c_max_i64)(_d2c_a, _d2c_b); })
#define std_min(a, b) ({ __auto_type _d2c_a = (a); __auto_type _d2c_b = (b); \
    _Generic((_d2c_a), double: d2c_min_f64, default: d2c_min_i64)(_d2c_a, _d2c_b); })

#endif /* __cplusplus */

#define dart_str(x) dstr_as(x)
/* 目标类型非基本类型（类型参数 / 对象 / 动态）：统一转为 AnyGC*，不做数值拆箱。 */
#define d2c_dyn(x) _box_any(x)
#define _vptrRet(x) (x)
#define _toStr(x) dstr_as(x)
#define unmodifiable(x) (x)
#define of(x) (x)
#define listCopiedFrom(x) ((DList*)d2c_list_copy((AnyGC*)(x)))
#define DMap_from(x) (x)
#define promise_completeTyped(p, v) promise_complete((Promise*)(p), _box_any(v))
#define Promise_resolved(x) Promise_resolved_impl(_box_any(x))
#define promise_value(x) Promise_resolved(x)
#define dart_compareTo(a, b) d2c_compare_dval(d2c_as_dval(a), d2c_as_dval(b))
#define AsyncStateMachine__gcMark_impl(obj, flag) ((void)(obj), (void)(flag))
#define d2c_to_i64(x) d2c_unbox_i64(x)
#define d2c_to_f64(x) d2c_unbox_f64(x)
#define d2c_to_bool(x) d2c_unbox_bool(x)
#define dlist_push_box(xs, v) dlist_push_val((xs), d2c_as_dval(v))
#define dmap_put_i64(m, k, v) dmap_set_v((DMap*)(m), d2c_as_dval(k), d2c_as_dval(v))
#define dmap_at_i64(m, k) dmap_get_i64_v((DMap*)(m), d2c_as_dval(k))
#define dmap_at_f64(m, k) dmap_get_f64_v((DMap*)(m), d2c_as_dval(k))
#define dmap_at_bool(m, k) dmap_get_bool_v((DMap*)(m), d2c_as_dval(k))
#define dmap_at_str(m, k) dmap_get_str_v((DMap*)(m), d2c_as_dval(k))
#define dmap_at_obj(m, k) dmap_get_obj_v((DMap*)(m), d2c_as_dval(k))
#define dmap_at_is_null(m, k) dmap_missing_v((DMap*)(m), d2c_as_dval(k))
#define dstr_concat2(a, b) dstr_concat2_impl(dstr_as(a), dstr_as(b))
#define dstr_concat3(a, b, c) dstr_concat3_impl(dstr_as(a), dstr_as(b), dstr_as(c))
#define dstr_eq(a, b) dstr_eq_impl(dstr_as(a), dstr_as(b))
#define string_toUpper(s) string_toUpper_impl(dstr_as(s))
#define string_toLower(s) string_toLower_impl(dstr_as(s))
#define string_replaceFirst(s, from, to, start) string_replaceFirst_impl(dstr_as(s), dstr_as(from), dstr_as(to), d2c_to_i64(start))
#define string_replaceRange(s, a, b, r) string_replaceRange_impl(dstr_as(s), d2c_to_i64(a), d2c_to_i64(b), dstr_as(r))
#define string_padLeft(s, w, p) string_pad_impl(dstr_as(s), d2c_to_i64(w), dstr_as(p), 1)
#define string_padRight(s, w, p) string_pad_impl(dstr_as(s), d2c_to_i64(w), dstr_as(p), 0)
#define string_trimLeft(s) string_trimLeft_impl(dstr_as(s))
#define string_trimRight(s) string_trimRight_impl(dstr_as(s))
#define string_lastIndexOf(s, p, from) string_lastIndexOf_impl(dstr_as(s), dstr_as(p), d2c_to_i64(from))
#define string_codeUnitAt(s, i) string_codeUnitAt_impl(dstr_as(s), d2c_to_i64(i))
#define _anyToString(x) d2c_to_string(x)
#define _D2C_PICK(_1, _2, _3, _4, _5, N, ...) N
#define std_isnan(x) isnan(x)
#define std_isinf(x) isinf(x)
#define std_signbit(x) signbit(x)
#define std_round(x) llround(x)
#define std_floor(x) floor(x)
#define std_ceil(x) ceil(x)
#define std_vector_at(v, i) (((int64_t*)((v)->data))[(i)])
#define string_npos (-1LL)

#ifdef __cplusplus
extern "C" {
#endif
int64_t d2c_compare_to(const void* info, AnyGC* self, AnyGC* other);
int64_t duration_ms(Duration* d);
string string_trim(string s);
const char* dstr_c_str(string s);
#ifdef __cplusplus
}
#endif

#endif /* DART2C_INTERNAL */

#endif /* DART2C_H */
