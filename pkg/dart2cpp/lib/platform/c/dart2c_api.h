/* dart2c_api.h — 生成代码用的 _Generic。编译 dart2c.c 时不包含。
 * 只由 dart2c.h 包含，顺序不能调。 */

#define dart_is(x) _d2_c_dispatch(x, \
    DVal: dart_is_dval, \
    int64_t: dart_is_true_i64, \
    int: dart_is_true_int, \
    double: dart_is_true_f64, \
    bool: dart_is_true_bool, \
    String: dart_is_true_str, \
    default: dart_is_obj)
/* _Generic 的控制表达式不求值，x 只在实参位置求值一次。 */
#define d2c_is_kind(x, k, n) _Generic((x), \
    DVal: d2c_is_kind_dval, \
    int64_t: d2c_is_kind_i64, \
    int: d2c_is_kind_int, \
    double: d2c_is_kind_f64, \
    bool: d2c_is_kind_bool, \
    String: d2c_is_kind_str, \
    default: d2c_is_kind_ptr)((x), (k), (n))
#define d2c_is_class(x, t, n) _Generic((x), \
    DVal: d2c_is_class_dval, \
    int64_t: d2c_is_class_never_i64, \
    int: d2c_is_class_never_i64, \
    double: d2c_is_class_never_f64, \
    bool: d2c_is_class_never_bool, \
    String: d2c_is_class_never_str, \
    default: d2c_is_class_ptr)((x), (const ClassInfo*)(t), (n))
#define dart_is_null(x) _d2_c_dispatch(x, \
    DVal: dart_is_null_dval, \
    int64_t: dart_is_null_false_i64, \
    int: dart_is_null_false_int, \
    double: dart_is_null_false_f64, \
    bool: dart_is_null_false_bool, \
    String: dart_is_null_false_str, \
    default: dart_is_null_ptr)
#define std_abs(x) ({ __auto_type _d2c_a = (x); \
    _Generic((_d2c_a), double: fabs, default: llabs)(_d2c_a); })
#define std_remainder(a, b) fmod((a), (b))
#define d2c_mod(a, b) ({ __auto_type _d2c_ma = (a); __auto_type _d2c_mb = (b); \
    _Generic((_d2c_ma + _d2c_mb), double: d2c_mod_f64, default: d2c_mod_i64)(_d2c_ma, _d2c_mb); })

/* 参数只求值一次，避免语句表达式里的标号被展开两份。 */
#define _d2_c_dispatch(x, ...) \
    ({ __auto_type _d2c_v = (x); _Generic((_d2c_v), __VA_ARGS__)(_d2c_v); })

#define string_from(x) _d2_c_dispatch(x, \
    String: string_id, \
    DVal: object_to_string_value, \
    int64_t: int_to_string, \
    int: int_to_string32, \
    double: double_to_string, \
    bool: bool_to_string, \
    char*: string_from_c_str, \
    const char*: string_from_c_str, \
    default: object_to_string_ptr)

#define d2c_as_dval(x) _d2_c_dispatch(x, \
    DVal: dval_id, \
    String: dval_str_impl, \
    int64_t: dval_i64, \
    int: dval_from_int, \
    double: dval_f64, \
    bool: dval_bool, \
    default: dval_from_ptr)

#define d2c_to_string(x) _d2_c_dispatch(x, \
    String: string_id, \
    DVal: object_to_string_value, \
    default: d2c_obj_to_string)
#define dval_str(x) d2c_as_dval(x)
#define string_replace_all(s, from, to) \
    ({ __auto_type _d2c_s = (s); __auto_type _d2c_from = (from); __auto_type _d2c_to = string_from(to); \
       _Generic((_d2c_from), String: string_replace_all_pattern, RegExp*: string_replace_all_regexp)(_d2c_s, _d2c_from, _d2c_to); })
#define string_split(s, sep) \
    ({ __auto_type _d2c_s = (s); __auto_type _d2c_sep = (sep); \
       _Generic((_d2c_sep), String: string_split_pattern, RegExp*: string_split_regexp)(_d2c_s, _d2c_sep); })

#define print(x) _d2_c_dispatch(x, \
    String: print_string, \
    DVal: print_value, \
    int64_t: print_int, \
    int: print_int32, \
    double: print_double, \
    bool: print_bool, \
    char*: print_cstr, \
    const char*: print_cstr, \
    default: print_object)

#define _box_any(x) _d2_c_dispatch(x, \
    DVal: dval_box, \
    String: _box_str_impl, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    bool: _box_bool_impl, \
    default: _box_any_ptr)

#define _box_i64(x) _d2_c_dispatch(x, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_f64(x) _d2_c_dispatch(x, \
    double: _box_f64_impl, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_bool(x) _d2_c_dispatch(x, \
    bool: _box_bool_impl, \
    int: _box_bool_int, \
    int64_t: _box_i64_impl, \
    DVal: dval_box, \
    default: _box_any_ptr)
#define _box_str(x) _d2_c_dispatch(x, \
    String: _box_str_impl, \
    DVal: dval_box, \
    int64_t: _box_i64_impl, \
    int: _box_from_int, \
    double: _box_f64_impl, \
    bool: _box_bool_impl, \
    default: _box_any_ptr)
#define string_unbox(x) _d2_c_dispatch(x, \
    String: string_id, \
    DVal: dval_as_str, \
    int64_t: int_to_string, \
    int: int_to_string32, \
    double: double_to_string, \
    bool: bool_to_string, \
    default: string_unbox_impl)
#define d2c_unbox_i64(x) _d2_c_dispatch(x, \
    int64_t: d2c_id_i64, \
    int: d2c_i64_from_int, \
    double: d2c_i64_from_f64, \
    bool: d2c_i64_from_bool, \
    DVal: dval_as_i64, \
    String: d2c_i64_from_str, \
    default: d2c_unbox_i64_impl)
#define d2c_unbox_f64(x) _d2_c_dispatch(x, \
    double: d2c_id_f64, \
    int64_t: d2c_f64_from_i64, \
    int: d2c_f64_from_i64, \
    DVal: dval_as_f64, \
    String: d2c_f64_from_str, \
    default: d2c_unbox_f64_impl)
#define d2c_unbox_bool(x) _d2_c_dispatch(x, \
    bool: d2c_id_bool, \
    int64_t: d2c_bool_from_i64, \
    int: d2c_bool_from_i64, \
    DVal: dval_as_bool, \
    String: d2c_bool_from_str, \
    default: d2c_unbox_bool_impl)
/* 运行库形参是具体指针类型，生成代码传的是任意对象指针。C 里在调用处补转换；
 * 写成 `(name)(...)` 可绕开宏，生成代码自己定义同名函数时用这种写法。 */
#define sm_await(p) (sm_await)((Promise*)(void*)(p))
#define promise_delayed(t, c) (promise_delayed)((t), (AnyGC*)(void*)(c))
#define _promise_then_call(p, f) (_promise_then_call)((AnyGC*)(void*)(p), (AnyGC*)(void*)(f))
#define list_generate(n, g) (list_generate)((n), (AnyGC*)(void*)(g))
#define _iface_adapter(o, i) (_iface_adapter)((AnyGC*)(void*)(o), (i))
#define string_from_char_codes(x) (string_from_char_codes)((AnyGC*)(void*)(x))
#define map_from_entries(x) (map_from_entries)((AnyGC*)(void*)(x))
#define std_max(a, b) ({ __auto_type _d2c_a = (a); __auto_type _d2c_b = (b); \
    _Generic((_d2c_a), double: d2c_max_f64, default: d2c_max_i64)(_d2c_a, _d2c_b); })
#define std_min(a, b) ({ __auto_type _d2c_a = (a); __auto_type _d2c_b = (b); \
    _Generic((_d2c_a), double: d2c_min_f64, default: d2c_min_i64)(_d2c_a, _d2c_b); })


#define dart_to_string(x) string_from(x)
/* 目标类型非基本类型（类型参数 / 对象 / 动态）：统一转为 AnyGC*，不做数值拆箱。 */
#define d2c_dyn(x) _box_any(x)
#define _vptr_ret(x) (x)
#define _to_str(x) string_from(x)
#define unmodifiable(x) (x)
#define of(x) (x)
#define list_from(x) ((List*)d2c_list_copy((AnyGC*)(x)))
#define map_from(x) (x)
#define promise_complete_typed(p, v) promise_complete((Promise*)(p), _box_any(v))
#define promise_resolved(x) promise_resolved_impl(_box_any(x))
#define promise_value(x) promise_resolved(x)
#define dart_compare_to(a, b) d2c_compare_dval(d2c_as_dval(a), d2c_as_dval(b))
#define async_state_machine__gc_mark_impl(obj, flag) ((void)(obj), (void)(flag))
#define d2c_to_i64(x) d2c_unbox_i64(x)
#define d2c_to_f64(x) d2c_unbox_f64(x)
#define d2c_to_bool(x) d2c_unbox_bool(x)
#define list_add(xs, v) list_add_value((xs), d2c_as_dval(v))
#define map_set(m, k, v) map_set_value((Map*)(m), d2c_as_dval(k), d2c_as_dval(v))
#define map_at_int(m, k) map_get_int((Map*)(m), d2c_as_dval(k))
#define map_at_double(m, k) map_get_double((Map*)(m), d2c_as_dval(k))
#define map_at_bool(m, k) map_get_bool((Map*)(m), d2c_as_dval(k))
#define map_at_string(m, k) map_get_string((Map*)(m), d2c_as_dval(k))
#define map_at_object(m, k) map_get_object((Map*)(m), d2c_as_dval(k))
#define map_missing(m, k) map_missing_value((Map*)(m), d2c_as_dval(k))
#define string_plus(a, b) string_plus_impl(string_from(a), string_from(b))
#define string_plus3(a, b, c) string_plus3_impl(string_from(a), string_from(b), string_from(c))
#define string_equals(a, b) string_equals_impl(string_from(a), string_from(b))
#define string_to_upper_case(s) string_to_upper_case_impl(string_from(s))
#define string_to_lower_case(s) string_to_lower_case_impl(string_from(s))
#define string_replace_first(s, from, to, start) string_replace_first_impl(string_from(s), string_from(from), string_from(to), d2c_to_i64(start))
#define string_replace_range(s, a, b, r) string_replace_range_impl(string_from(s), d2c_to_i64(a), d2c_to_i64(b), string_from(r))
#define string_pad_left(s, w, p) string_pad_impl(string_from(s), d2c_to_i64(w), string_from(p), 1)
#define string_pad_right(s, w, p) string_pad_impl(string_from(s), d2c_to_i64(w), string_from(p), 0)
#define string_trim_left(s) string_trim_left_impl(string_from(s))
#define string_trim_right(s) string_trim_right_impl(string_from(s))
#define string_last_index_of(s, p, from) string_last_index_of_impl(string_from(s), string_from(p), d2c_to_i64(from))
#define string_code_unit_at(s, i) string_code_unit_at_impl(string_from(s), d2c_to_i64(i))
#define _any_to_string(x) d2c_to_string(x)
#define _d2_c_pick(_1, _2, _3, _4, _5, N, ...) N
#define std_isnan(x) isnan(x)
#define std_isinf(x) isinf(x)
#define std_signbit(x) signbit(x)
#define std_round(x) llround(x)
#define std_floor(x) floor(x)
#define std_ceil(x) ceil(x)
#define std_vector_at(v, i) (((int64_t*)((v)->data))[(i)])
#define string_not_found (-1LL)

int64_t d2c_compare_to(const void* info, AnyGC* self, AnyGC* other);
int64_t duration_ms(Duration* d);
String string_trim(String s);
const char* string_c_str(String s);

