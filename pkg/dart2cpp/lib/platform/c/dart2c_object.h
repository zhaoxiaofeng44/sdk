/* dart2c_object.h — 对象头、ClassInfo、字符串句柄、精确根、异常帧。
 * 只由 dart2c.h 包含，顺序不能调。 */
typedef struct ClassInfo ClassInfo;
typedef struct DStr String;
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
    String (*toString)(AnyGC*); \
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

String string_lit(const char* s);
String string_plus_impl(String a, String b);
String string_plus3_impl(String a, String b, String c);
String string_plus_n(int n, const String* parts);
String string_id(String s);
const char* string_chars(String s);

/* 虚表返回 AnyGC* 时，把 string 装箱 / 拆箱。 */
AnyGC* _box_str_impl(String s);
String string_unbox_impl(const void* p);

void print_string(String s);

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
    String value;
} StringBox;

typedef struct Duration {
    AnyGC base;
    int64_t micros;
} Duration;

typedef struct StringBuffer {
    AnyGC base;
    char* data;
    int length;
    String _buf;
} StringBuffer;
extern const ClassInfo StringBuffer_classInfo;
StringBuffer* string_buffer_init(StringBuffer* self);

extern AnyGC* _async_error;
void gc_destroy_free(AnyGC* obj);
void d2c_mark_child(void* obj, int flag);
void gc_collect(void);
int gc_report_alive(const char* label);

/* 精确根。var 必须是对象指针局部变量。
 * 槽在静态数组里，满了才扩容；压栈本身是内联的。 */
extern AnyGC*** d2c_pin_at;
extern int d2c_pin_n;
extern int d2c_pin_cap;
void d2c_pin_grow(void);
void d2c_unpin_cleanup(void* slot_ptr);

static inline void* d2c_pin_push(AnyGC** slot) {
    if (d2c_pin_n == d2c_pin_cap) d2c_pin_grow();
    d2c_pin_at[d2c_pin_n++] = slot;
    return slot;
}

#define D2C_PIN(var) \
    void* d2c_pin_##var __attribute__((cleanup(d2c_unpin_cleanup))) = \
        d2c_pin_push((AnyGC**)&(var))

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
String string_null(void);
bool string_is_null(String s);
D2C_NORETURN void dart_throw_obj(AnyGC* obj);
AnyGC* d2c_list_copy(AnyGC* iterable);
AnyGC* d2c_ex_object(void);
/* catch 体里的 rethrow 抛出进入该 catch 时的异常，而不是之后嵌套抛出的异常。 */
D2C_NORETURN void d2c_rethrow_saved(int kind, String msg, AnyGC* obj);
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
extern String g_ex_msg;
extern DExFrame* g_ex_frame;

D2C_NORETURN D2C_COLD void dart_throw_kind(int kind, String msg);
D2C_NORETURN D2C_COLD void dart_rethrow(void);
/* 当前异常的 toString()：按 kind 补 Dart 的前缀（"Bad state: " 等）。 */
String d2c_ex_text(void);
#define D2C_UNREACHABLE() dart_throw_kind(DART_EX_STATE, string_lit("unreachable"))
uint64_t dart2cpp_type_id(const char* s);
String d2c_trace_get(void);
void d2c_trace_set(String s);
