/* dart2c_value.h — DVal 与标量装箱。
 * 只由 dart2c.h 包含，顺序不能调。 */
/* ── 带标签的值。泛型字段和集合元素都用它，避免 C++ 模板。 ── */
typedef struct DVal {
    uint8_t kind; /* 0 null, 1 i64, 2 f64, 3 bool, 4 string, 5 object */
    union {
        int64_t i64;
        double f64;
        bool b;
        String str;
        AnyGC* obj;
    } as;
} DVal;

/* 构造函数放在头文件里。内联之后编译器会把 16 字节的清零收成两条存储。 */
static inline DVal dval_null(void) {
    DVal v;
    memset(&v, 0, sizeof v);
    return v;
}
static inline DVal dval_i64(int64_t x) {
    DVal v = dval_null();
    v.kind = 1;
    v.as.i64 = x;
    return v;
}
static inline DVal dval_f64(double x) {
    DVal v = dval_null();
    v.kind = 2;
    v.as.f64 = x;
    return v;
}
static inline DVal dval_bool(bool x) {
    DVal v = dval_null();
    v.kind = 3;
    v.as.b = x;
    return v;
}
static inline DVal dval_str_impl(String x) {
    DVal v = dval_null();
    v.kind = 4;
    v.as.str = x;
    return v;
}
static inline DVal dval_obj(AnyGC* x) {
    DVal v = dval_null();
    v.kind = 5;
    v.as.obj = x;
    return v;
}
static inline DVal dval_id(DVal v) { return v; }
static inline DVal dval_from_int(int v) { return dval_i64(v); }
DVal dval_from_ptr(void* p);
static inline int64_t dval_as_i64(DVal v) {
    if (v.kind == 1) return v.as.i64;
    if (v.kind == 2) return (int64_t)v.as.f64;
    if (v.kind == 3) return v.as.b ? 1 : 0;
    return 0;
}
static inline double dval_as_f64(DVal v) {
    if (v.kind == 2) return v.as.f64;
    if (v.kind == 1) return (double)v.as.i64;
    return 0;
}
static inline bool dval_as_bool(DVal v) {
    if (v.kind == 3) return v.as.b;
    return dval_as_i64(v) != 0;
}
String dval_as_str(DVal v);
static inline AnyGC* dval_as_obj(DVal v) { return v.kind == 5 ? v.as.obj : NULL; }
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
static inline int64_t d2c_i64_from_str(String s) {
    const char* p = string_chars(s);
    return p ? (int64_t)strtoll(p, NULL, 10) : 0;
}
static inline double d2c_id_f64(double v) { return v; }
static inline double d2c_f64_from_i64(int64_t v) { return (double)v; }
static inline double d2c_f64_from_str(String s) {
    const char* p = string_chars(s);
    return p ? strtod(p, NULL) : 0;
}
static inline bool d2c_id_bool(bool v) { return v; }
static inline bool d2c_bool_from_i64(int64_t v) { return v != 0; }
static inline bool d2c_bool_from_str(String s) {
    const char* p = string_chars(s);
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
