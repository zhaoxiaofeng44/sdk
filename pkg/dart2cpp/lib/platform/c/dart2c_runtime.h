/* dart2c_runtime.h — DateTime、Duration、Record、动态索引、原生调用、类型测试。
 * 只由 dart2c.h 包含，顺序不能调。 */
typedef struct DateTime {
    AnyGC base;
    int64_t micros;
} DateTime;
DateTime* date_time_now(void);

typedef struct Duration {
    AnyGC base;
    int64_t micros;
} Duration;
int64_t duration_ms(Duration* d);
int64_t duration_ticks(int64_t ms);
Duration* duration_milliseconds(int64_t ms);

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

typedef struct DartExceptionValue {
    int kind;
    String message;
} DartExceptionValue;
typedef struct DartExceptionBox {
    AnyGC base;
    DartExceptionValue value;
} DartExceptionBox;
#define dart_exception_kind_state_error DART_EX_STATE

AnyGC* d2c_dyn_index(AnyGC* obj, AnyGC* key);
void d2c_dyn_set_index(AnyGC* obj, AnyGC* key, AnyGC* value);
int64_t d2c_compare_dval(DVal a, DVal b);

/* 退出路径的异步泵排水钩子（裸机无 atexit 时由启动代码调用） */
void d2c_async_drain(void);

int64_t dart2cpp_host_load_library(String name);
int64_t dart2cpp_host_loaded_count(void);
int64_t dart2cpp_host_lookup(int64_t handle, String symbol);
void dart2cpp_host_call(int64_t fn, const dart2cpp_slot* args, int64_t argc, dart2cpp_slot* out);

const ClassInfo* _iface_adapter(AnyGC* obj, const ClassInfo* iface);

/* `x is T`：用户类型走 ClassInfo 链；内建类型按 DVal 种类 / 装箱判断。 */
enum {
    D2C_IS_INT = 1, D2C_IS_DOUBLE, D2C_IS_BOOL, D2C_IS_STRING, D2C_IS_NUM,
    D2C_IS_LIST, D2C_IS_SET, D2C_IS_MAP
};
bool d2c_ci_is(const ClassInfo* ci, const ClassInfo* target);
bool dart_is_dval(DVal v);
bool d2c_is_class_dval(DVal v, const ClassInfo* target, bool allow_null);
bool d2c_is_kind_dval(DVal v, int kind, bool allow_null);
