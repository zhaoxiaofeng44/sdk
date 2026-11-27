/* dart2c_runtime.h — DateTime、record、原生调用、类型测试。
 * 只由 dart2c.h 包含，顺序不能调。 */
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
    String message;
} DartExceptionValue;
typedef struct DartExceptionBox {
    AnyGC base;
    DartExceptionValue value;
} DartExceptionBox;
#define dart_exception_kind_state_error DART_EX_STATE
bool dart_is_obj(const void* p);
bool dart_is_dval(DVal v);
static inline bool dart_is_true_i64(int64_t v) { (void)v; return true; }
static inline bool dart_is_true_int(int v) { (void)v; return true; }
static inline bool dart_is_true_f64(double v) { (void)v; return true; }
static inline bool dart_is_true_bool(bool v) { (void)v; return true; }
static inline bool dart_is_true_str(String v) { (void)v; return true; }
static inline bool dart_is_null_ptr(const void* p) { return p == NULL; }
static inline bool dart_is_null_dval(DVal v) { return v.kind == 0; }
static inline bool dart_is_null_false_i64(int64_t v) { (void)v; return false; }
static inline bool dart_is_null_false_int(int v) { (void)v; return false; }
static inline bool dart_is_null_false_f64(double v) { (void)v; return false; }
static inline bool dart_is_null_false_bool(bool v) { (void)v; return false; }
static inline bool dart_is_null_false_str(String v) { (void)v; return false; }
AnyGC* d2c_dyn_index(AnyGC* obj, AnyGC* key);
void d2c_dyn_set_index(AnyGC* obj, AnyGC* key, AnyGC* value);

int64_t dart2cpp_host_load_library(String name);
int64_t dart2cpp_host_loaded_count(void);
int64_t dart2cpp_host_lookup(int64_t handle, String symbol);
void dart2cpp_host_call(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out);

Promise* promise_resolved_impl(AnyGC* value);
List* list_generate(int64_t count, AnyGC* gen);
bool iterator_move_next(AnyGC* it);
AnyGC* iterator_current(AnyGC* it);
const ClassInfo* _iface_adapter(AnyGC* obj, const ClassInfo* iface);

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
static inline bool d2c_is_kind_str(String v, int k, bool n) { (void)v; (void)n; return k == D2C_IS_STRING; }
static inline bool d2c_is_class_never_i64(int64_t v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_f64(double v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_bool(bool v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }
static inline bool d2c_is_class_never_str(String v, const ClassInfo* t, bool n) { (void)v; (void)t; (void)n; return false; }

Promise* _promise_then_call(AnyGC* promise, AnyGC* onValue);
AnyGC* stream_to_list_promise(AnyGC* stream);
DateTime* date_time_now(void);
String string_from_char_codes(AnyGC* list);
void string_buffer_writeln(StringBuffer* sb, String value);
int64_t duration_ticks(int64_t ms);
Duration* duration_milliseconds(int64_t ms);
Map* map_from_entries(AnyGC* entries);

typedef void* std_function;

extern const ClassInfo StringBox_classInfo;
StringBox* string_box_init(StringBox* self, String v);
