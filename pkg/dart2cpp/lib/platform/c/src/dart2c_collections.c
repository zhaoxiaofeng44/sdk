/* dart2c_collections.c — 装箱、List / Set / Map。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
/* ── 装箱字符串 ── */

typedef struct DBoxStr {
    AnyGC base;
    String value;
} DBoxStr;

static void d_box_str_gc_mark(AnyGC* obj, int flag) {
    (void)obj;
    (void)flag;
}

static const ClassInfo DBoxStr_classInfo = {
    .typeId = 1, .typeName = "StringBox", .destroy = gc_destroy_free, .gcMark = d_box_str_gc_mark,
};

AnyGC* _box_str_impl(String s) {
    DBoxStr* b = (DBoxStr*)gc_alloc(sizeof(DBoxStr), &DBoxStr_classInfo);
    b->value = s;
    return (AnyGC*)b;
}

String string_unbox_impl(const void* p) {
    if (p == NULL) return string_intern_c_str(NULL);
    return ((const DBoxStr*)p)->value;
}

/* ── List<string> ── */

void d2c_mark_dval(DVal v, int flag) {
    if (v.kind == 5 && v.as.obj != NULL) d2c_mark_child(v.as.obj, flag);
}

static void d_array_gc_mark(AnyGC* obj, int flag) {
    DArray* arr = (DArray*)obj;
    for (int i = 0; i < arr->length; i++) d2c_mark_dval(arr->items[i], flag);
}

static int darray_items_inside(const DArray* arr) {
    return arr->items == (DVal*)(arr + 1);
}

static void d_array_destroy(AnyGC* obj) {
    DArray* arr = (DArray*)obj;
    if (arr->items != NULL && !darray_items_inside(arr)) d2c_free(arr->items);
    arr->items = NULL;
    arr->_storage = NULL;
}

static void list_gc_mark(AnyGC* obj, int flag) {
    List* xs = (List*)obj;
    if (xs->data != NULL) d2c_mark_child((AnyGC*)xs->data, flag);
}

static const ClassInfo DArray_classInfo = {
    .typeId = 2, .typeName = "Array", .destroy = d_array_destroy, .gcMark = d_array_gc_mark,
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
            return string_equals_impl(a.as.str, b.as.str);
        case 5:
            if (a.as.obj == b.as.obj) return 1;
            return d2c_is_record(a.as.obj) && d2c_is_record(b.as.obj) && d2c_record_eq(a.as.obj, b.as.obj);
        default: return 1;
    }
}

static AnyGC* box_val(DVal v);
static DVal unbox_val(AnyGC* p);

D2C_CONST ListClassInfo List_info;
D2C_CONST SetClassInfo Set_info;
D2C_CONST MapClassInfo Map_info;
D2C_CONST ClassInfo MapEntry_info;
D2C_CONST ClassInfo IntBox_info;
D2C_CONST ClassInfo BoxF64_info;
D2C_CONST ClassInfo BoxBool_info;
extern const ClassInfo StringBox_classInfo;

List* list_new(void) {
    List* xs = (List*)gc_alloc(sizeof(List), (const ClassInfo*)&List_info);
    xs->data = darray_new(0);
    xs->_data = xs->data;
    return xs;
}

List* list_of(int n, const DVal* items) {
    List* xs = list_new();
    for (int i = 0; i < n; i++) darray_push(xs->data, items[i]);
    return xs;
}

List* list_of_strings(int n, const String* items) {
    List* xs = list_new();
    for (int i = 0; i < n; i++) darray_push(xs->data, dval_str_impl(items[i]));
    return xs;
}

D2C_NORETURN D2C_COLD static void d2c_index_error(int64_t i, int64_t n) {
    char buf[96];
    snprintf(buf, sizeof buf, "(index): Index out of range: index should be less than %d: %d", (int)n, (int)i);
    if (n == 0) snprintf(buf, sizeof buf, "(index): Index out of range: no indices are valid: %d", (int)i);
    dart_throw_kind(DART_EX_RANGE, string_intern_c_str(buf));
}
D2C_NORETURN D2C_COLD static void d2c_no_element(void) { dart_throw_kind(DART_EX_STATE, string_lit("No element")); }

static DVal dlist_at(const List* xs, int i) {
    int n = list_length(xs);
    if (D2C_UNLIKELY(i < 0 || i >= n)) d2c_index_error(i, n);
    return xs->data->items[i];
}

String list_at_string(const List* xs, int i) { return dlist_at(xs, i).as.str; }
int64_t list_at_int(const List* xs, int i) { return dlist_at(xs, i).as.i64; }
double list_at_double(const List* xs, int i) { return dlist_at(xs, i).as.f64; }
bool list_at_bool(const List* xs, int i) { return dlist_at(xs, i).as.b; }
/* Object/dynamic 元素可能是标量，按需装箱，不能把 i64 当指针返回。 */
AnyGC* list_at_object(const List* xs, int i) { return dval_box(dlist_at(xs, i)); }

int dcoll_length(const AnyGC* obj) {
    if (obj == NULL || obj->classInfo == NULL) return 0;
    if (obj->classInfo->get_length) return (int)obj->classInfo->get_length((AnyGC*)obj);
    return 0;
}

int64_t list_at(List* xs, int64_t i) { return list_at_int(xs, (int)i); }

List* list_filled(int64_t n, int64_t value) {
    List* xs = list_new();
    for (int64_t i = 0; i < n; i++) darray_push(xs->data, dval_i64(value));
    return xs;
}

static void dlist_put_at(List* xs, int64_t index, DVal value);
void list_set_int(List* xs, int64_t index, int64_t value) { dlist_put_at(xs, index, dval_i64(value)); }

DVal list_at_value(const List* xs, int i) {
    if (xs == NULL || xs->data == NULL || i < 0 || i >= xs->data->length) return dval_null();
    return xs->data->items[i];
}

static void dlist_put_at(List* xs, int64_t index, DVal value) {
    int n = xs == NULL || xs->data == NULL ? 0 : xs->data->length;
    if (index < 0 || index >= n) d2c_index_error(index, n);
    xs->data->items[index] = value;
}

void list_set_double(List* xs, int64_t index, double value) { dlist_put_at(xs, index, dval_f64(value)); }
void list_set_bool(List* xs, int64_t index, bool value) { dlist_put_at(xs, index, dval_bool(value)); }
void list_set_string(List* xs, int64_t index, String value) { dlist_put_at(xs, index, dval_str_impl(value)); }
void list_set_object(List* xs, int64_t index, AnyGC* value) { dlist_put_at(xs, index, dval_obj(value)); }
void list_set(List* xs, int64_t index, DVal value) { dlist_put_at(xs, index, value); }

Set* set_new(void) {
    Set* s = (Set*)gc_alloc(sizeof(Set), (const ClassInfo*)&Set_info);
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

static void dmap_rehash(Map* m) {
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

static void dmap_index_new(Map* m, int index) {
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

Map* map_new(void) {
    Map* m = (Map*)gc_alloc(sizeof(Map), (const ClassInfo*)&Map_info);
    m->keys = darray_new(0);
    m->values = darray_new(0);
    return m;
}

MapEntry* map_entry_new(DVal key, DVal value) {
    MapEntry* e = (MapEntry*)gc_alloc(sizeof(MapEntry), &MapEntry_info);
    e->key = key;
    e->value = value;
    return e;
}

Map* map_of(int n, AnyGC** entries) {
    Map* m = map_new();
    for (int i = 0; i < n; i++) {
        MapEntry* e = (MapEntry*)entries[i];
        darray_push(m->keys, e->key);
        darray_push(m->values, e->value);
        dmap_index_new(m, m->keys->length - 1);
    }
    return m;
}

static int dmap_find(Map* map, DVal key);

Map* map_of_pairs(int n, const DVal* kv) {
    Map* m = map_new();
    for (int i = 0; i < n; i++) map_set_value(m, kv[2 * i], kv[2 * i + 1]);
    return m;
}

Set* set_of(int n, const DVal* items) {
    Set* s = set_new();
    for (int i = 0; i < n; i++) {
        bool dup = false;
        for (int j = 0; j < s->data->length && !dup; j++) dup = dval_eq(s->data->items[j], items[i]);
        if (!dup) darray_push(s->data, items[i]);
    }
    return s;
}

static int dmap_find(Map* map, DVal key) {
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

DVal map_get(Map* map, DVal key) {
    int i = map == NULL ? -1 : dmap_find(map, key);
    return i < 0 ? dval_null() : map->values->items[i];
}
int64_t map_get_int(Map* map, DVal key) { return dval_as_i64(map_get(map, key)); }
double map_get_double(Map* map, DVal key) { return dval_as_f64(map_get(map, key)); }
bool map_get_bool(Map* map, DVal key) { return dval_as_bool(map_get(map, key)); }
String map_get_string(Map* map, DVal key) {
    DVal v = map_get(map, key);
    return v.kind == 0 ? string_null() : dval_as_str(v);
}
AnyGC* map_get_object(Map* map, DVal key) { return box_val(map_get(map, key)); }
bool map_missing_value(Map* map, DVal key) { return map == NULL || dmap_find(map, key) < 0; }

static int64_t map_at_int(Map* map, String key) { return map_get_int(map, dval_str_impl(key)); }
static bool map_missing(Map* map, String key) { return map_missing_value(map, dval_str_impl(key)); }

void map_set_string(Map* map, String key, DVal value) { map_set_value(map, dval_str_impl(key), value); }
void map_set_value(Map* map, DVal k, DVal value) {
    int i = dmap_find(map, k);
    if (i < 0) {
        darray_push(map->keys, k);
        darray_push(map->values, value);
        dmap_index_new(map, map->keys->length - 1);
    } else {
        map->values->items[i] = value;
    }
}
void map_set_int(Map* map, String key, int64_t value) { map_set_string(map, key, dval_i64(value)); }

int64_t map_at(Map* map, String key) { return map_at_int(map, key); }
void map_set_int_for_string(Map* map, String key, int64_t value) { map_set_int(map, key, value); }
bool map_missing_string(Map* map, String key) { return map_missing(map, key); }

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

void list_add_value(List* xs, DVal v) {
    if (xs == NULL || xs->data == NULL) return;
    darray_push(xs->data, v);
}

void list_clear(List* xs) {
    if (xs != NULL && xs->data != NULL) xs->data->length = 0;
}

bool list_contains(const List* xs, DVal want) {
    if (xs == NULL || xs->data == NULL) return false;
    for (int i = 0; i < xs->data->length; i++) if (dval_eq(xs->data->items[i], want)) return true;
    return false;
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
    String parts[5] = {string_lit("type '"), string_intern_c_str(have), string_lit("' is not a subtype of type '"),
                       string_intern_c_str(want), string_lit("' in type cast")};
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

static int64_t list_len(AnyGC* self) { return list_length((List*)self); }
static bool list_is_empty(AnyGC* self) { return list_length((List*)self) == 0; }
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
D2C_CONST ListClassInfo Iterable_info;
/* where/map/take 等在 Dart 里返回惰性 Iterable：这里仍物化成 DList，只换 ClassInfo，
   让 toString 打印 (a, b)，`is List` 为 false。 */
static AnyGC* as_iterable(AnyGC* xs) {
    if (xs != NULL) xs->classInfo = (const ClassInfo*)&Iterable_info;
    return xs;
}
static DArray* iter_items(AnyGC* p) {
    if (p == NULL || p->classInfo == NULL) return NULL;
    if (p->classInfo == (const ClassInfo*)&List_info) return ((List*)p)->data;
    if (p->classInfo == (const ClassInfo*)&Iterable_info) return ((List*)p)->data;
    if (p->classInfo == (const ClassInfo*)&Set_info) return ((Set*)p)->data;
    return NULL;
}
static void range_check(int start, int end, int n) {
    if (start < 0 || start > n) d2c_index_error(start, n + 1);
    if (end < start || end > n) d2c_index_error(end, n + 1);
}
static List* list_slice(List* xs, int start, int end) {
    List* out = list_new();
    for (int i = start; i < end; i++) darray_push(out->data, xs->data->items[i]);
    return out;
}
static void list_erase(List* xs, int start, int end) {
    DArray* a = xs->data;
    int k = end - start;
    if (k <= 0) return;
    memmove(a->items + start, a->items + end, (size_t)(a->length - end) * sizeof(DVal));
    a->length -= k;
}

static AnyGC* list_first(AnyGC* self) {
    List* xs = (List*)self;
    if (list_length(xs) == 0) d2c_no_element();
    return box_val(xs->data->items[0]);
}
static AnyGC* list_last(AnyGC* self) {
    List* xs = (List*)self;
    if (list_length(xs) == 0) d2c_no_element();
    return box_val(xs->data->items[xs->data->length - 1]);
}
static AnyGC* list_single(AnyGC* self) {
    List* xs = (List*)self;
    if (list_length(xs) == 0) d2c_no_element();
    if (list_length(xs) > 1) dart_throw_kind(DART_EX_STATE, string_lit("Too many elements"));
    return box_val(xs->data->items[0]);
}
static void list_add_vt(AnyGC* self, AnyGC* v) {
    darray_push(((List*)self)->data, unbox_val(v));
}
static AnyGC* list_remove_at(AnyGC* self, AnyGC* index) {
    List* xs = (List*)self;
    int i = arg_int(index, -1);
    DVal old = dlist_at(xs, i);
    list_erase(xs, i, i + 1);
    return box_val(old);
}
static AnyGC* list_remove_last(AnyGC* self) {
    List* xs = (List*)self;
    int n = list_length(xs);
    if (n == 0) d2c_index_error(-1, 0);
    DVal old = xs->data->items[n - 1];
    xs->data->length--;
    return box_val(old);
}
bool list_remove(List* xs, DVal want) {
    if (xs == NULL || xs->data == NULL) return false;
    for (int i = 0; i < xs->data->length; i++) {
        if (!dval_eq(xs->data->items[i], want)) continue;
        list_erase(xs, i, i + 1);
        return true;
    }
    return false;
}
static bool list_remove_vt(AnyGC* self, AnyGC* v) { return list_remove((List*)self, unbox_val(v)); }
static bool list_contains_vt(AnyGC* self, AnyGC* v) { return list_contains((List*)self, unbox_val(v)); }
static int64_t list_index_of(AnyGC* self, AnyGC* v, AnyGC* start) {
    DVal want = unbox_val(v);
    List* xs = (List*)self;
    int i = arg_int(start, 0);
    if (i < 0) i = 0;
    for (; i < xs->data->length; i++) if (dval_eq(xs->data->items[i], want)) return i;
    return -1;
}
static int64_t list_index_where(AnyGC* self, AnyGC* pred, AnyGC* start) {
    List* xs = (List*)self;
    int i = arg_int(start, 0);
    if (i < 0) i = 0;
    for (; i < xs->data->length; i++) if (truthy(call1(pred, box_val(xs->data->items[i])))) return i;
    return -1;
}
static int64_t list_last_index_where(AnyGC* self, AnyGC* pred, AnyGC* start) {
    List* xs = (List*)self;
    int i = arg_int(start, xs->data->length - 1);
    if (i >= xs->data->length) i = xs->data->length - 1;
    for (; i >= 0; i--) if (truthy(call1(pred, box_val(xs->data->items[i])))) return i;
    return -1;
}
static AnyGC* list_where(AnyGC* self, AnyGC* pred) {
    List* xs = (List*)self;
    List* out = list_new();
    for (int i = 0; i < xs->data->length; i++) {
        if (truthy(call1(pred, box_val(xs->data->items[i])))) darray_push(out->data, xs->data->items[i]);
    }
    return as_iterable((AnyGC*)out);
}
static void list_filter_in_place(List* xs, AnyGC* pred, bool keep_matches) {
    DArray* a = xs->data;
    int w = 0;
    for (int i = 0; i < a->length; i++) {
        DVal v = a->items[i];
        if (truthy(call1(pred, box_val(v))) == keep_matches) a->items[w++] = v;
    }
    a->length = w;
}
static void list_remove_where(AnyGC* self, AnyGC* pred) { list_filter_in_place((List*)self, pred, false); }
static void list_retain_where(AnyGC* self, AnyGC* pred) { list_filter_in_place((List*)self, pred, true); }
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
        if (hit >= 0) dart_throw_kind(DART_EX_STATE, string_lit("Too many elements"));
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
    List* xs = (List*)self;
    int i = 0;
    while (i < xs->data->length && truthy(call1(pred, box_val(xs->data->items[i])))) i++;
    return as_iterable((AnyGC*)list_slice(xs, 0, i));
}
static AnyGC* list_skip_while(AnyGC* self, AnyGC* pred) {
    List* xs = (List*)self;
    int i = 0;
    while (i < xs->data->length && truthy(call1(pred, box_val(xs->data->items[i])))) i++;
    return as_iterable((AnyGC*)list_slice(xs, i, xs->data->length));
}
static AnyGC* list_to_set(AnyGC* self);
static AnyGC* list_plus(AnyGC* self, AnyGC* other) {
    List* out = list_slice((List*)self, 0, list_length((List*)self));
    DArray* b = iter_items(other);
    for (int i = 0; b != NULL && i < b->length; i++) darray_push(out->data, b->items[i]);
    return (AnyGC*)out;
}
static AnyGC* list_followed_by(AnyGC* self, AnyGC* other) { return as_iterable(list_plus(self, other)); }
static void list_clear_vt(AnyGC* self) { ((List*)self)->data->length = 0; }
static AnyGC* list_element_at(AnyGC* self, AnyGC* index) {
    return box_val(dlist_at((List*)self, arg_int(index, -1)));
}
static AnyGC* list_join(AnyGC* self, AnyGC* sep) {
    DArray* a = iter_items(self);
    int n = a == NULL ? 0 : a->length;
    if (n == 0) return _box_str_impl(string_lit(""));
    String s = sep == NULL ? string_lit("") : dval_as_str(unbox_val(sep));
    String* parts = (String*)d2c_xalloc(sizeof(String) * (size_t)(2 * n));
    int k = 0;
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = s;
        parts[k++] = dval_as_str(a->items[i]);
    }
    String out = dstr_join(k, parts);
    d2c_free(parts);
    return _box_str_impl(out);
}
static AnyGC* list_sublist(AnyGC* self, AnyGC* start, AnyGC* end) {
    List* xs = (List*)self;
    int n = list_length(xs);
    int a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    return (AnyGC*)list_slice(xs, a, b);
}
static AnyGC* list_get_range(AnyGC* self, AnyGC* start, AnyGC* end) {
    return as_iterable(list_sublist(self, start, end));
}
static AnyGC* list_take(AnyGC* self, AnyGC* count) {
    List* xs = (List*)self;
    int n = list_length(xs), k = arg_int(count, 0);
    return as_iterable((AnyGC*)list_slice(xs, 0, k < 0 ? 0 : k > n ? n : k));
}
static AnyGC* list_skip(AnyGC* self, AnyGC* count) {
    List* xs = (List*)self;
    int n = list_length(xs), k = arg_int(count, 0);
    return as_iterable((AnyGC*)list_slice(xs, k < 0 ? 0 : k > n ? n : k, n));
}
static void list_insert(AnyGC* self, AnyGC* index, AnyGC* v) {
    List* xs = (List*)self;
    int n = list_length(xs), i = arg_int(index, -1);
    if (i < 0 || i > n) d2c_index_error(i, n + 1);
    darray_push(xs->data, dval_null());
    DArray* a = xs->data;
    memmove(a->items + i + 1, a->items + i, (size_t)(n - i) * sizeof(DVal));
    a->items[i] = unbox_val(v);
}
static void list_add_all(AnyGC* self, AnyGC* other) {
    List* xs = (List*)self;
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
    DArray* a = ((List*)self)->data;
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
    List* out = list_new();
    for (int i = 0; a != NULL && i < a->length; i++) {
        DArray* part = iter_items(call1(fn, box_val(a->items[i])));
        for (int j = 0; part != NULL && j < part->length; j++) darray_push(out->data, part->items[j]);
    }
    return as_iterable((AnyGC*)out);
}
static AnyGC* list_identity(AnyGC* self) { return self; }
static AnyGC* list_as_map(AnyGC* self) {
    List* xs = (List*)self;
    Map* m = map_new();
    for (int i = 0; i < list_length(xs); i++) map_set_value(m, dval_i64(i), xs->data->items[i]);
    return (AnyGC*)m;
}
static AnyGC* list_reversed(AnyGC* self) {
    List* xs = (List*)self;
    List* out = list_new();
    for (int i = list_length(xs) - 1; i >= 0; i--) darray_push(out->data, xs->data->items[i]);
    return as_iterable((AnyGC*)out);
}
static void list_remove_range(AnyGC* self, AnyGC* start, AnyGC* end) {
    List* xs = (List*)self;
    int n = list_length(xs), a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    list_erase(xs, a, b);
}
static void list_fill_range(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* fill) {
    List* xs = (List*)self;
    int n = list_length(xs), a = arg_int(start, 0), b = arg_int(end, n);
    range_check(a, b, n);
    DVal v = unbox_val(fill);
    for (int i = a; i < b; i++) xs->data->items[i] = v;
}
static AnyGC* list_map(AnyGC* self, AnyGC* fn) {
    List* xs = (List*)self;
    List* out = list_new();
    for (int i = 0; i < xs->data->length; i++) {
        darray_push(out->data, unbox_val(call1(fn, box_val(xs->data->items[i]))));
    }
    return as_iterable((AnyGC*)out);
}
static AnyGC* list_reduce(AnyGC* self, AnyGC* fn) {
    List* xs = (List*)self;
    if (list_length(xs) == 0) d2c_no_element();
    DVal acc = xs->data->items[0];
    for (int i = 1; i < xs->data->length; i++) {
        acc = unbox_val(call2(fn, box_val(acc), box_val(xs->data->items[i])));
    }
    return box_val(acc);
}
AnyGC* d2c_list_copy(AnyGC* self) {
    DArray* a = iter_items(self);
    List* out = list_new();
    for (int i = 0; a != NULL && i < a->length; i++) darray_push(out->data, a->items[i]);
    return (AnyGC*)out;
}
static AnyGC* list_to_list(AnyGC* self) { return d2c_list_copy(self); }
static String list_to_string(AnyGC* self) {
    List* xs = (List*)self;
    int n = xs->data->length;
    if (n == 0) return string_lit("[]");
    String* parts = (String*)d2c_malloc(sizeof(String) * (size_t)(2 * n + 1));
    int k = 0;
    parts[k++] = string_lit("[");
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = string_lit(", ");
        parts[k++] = dval_as_str(xs->data->items[i]);
    }
    parts[k++] = string_lit("]");
    String out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}
static void list_foreach(AnyGC* self, AnyGC* fn) {
    List* xs = (List*)self;
    for (int i = 0; i < xs->data->length; i++) call1(fn, box_val(xs->data->items[i]));
}

typedef struct DIter {
    AnyGC base;
    List* xs;
    int index;
} DIter;
static void d_iter_gc_mark(AnyGC* obj, int flag) {
    DIter* it = (DIter*)obj;
    if (it->xs != NULL) d2c_mark_child(it->xs, flag);
}
static const ClassInfo DIter_info = { .typeName = "Iterator", .destroy = gc_destroy_free, .gcMark = d_iter_gc_mark };

/* Set 的迭代器复用 List 的：先把元素拷进一个新 List。 */
static AnyGC* list_get_iterator(AnyGC* self) {
    DIter* it = (DIter*)gc_alloc(sizeof(DIter), &DIter_info);
    DArray* a = iter_items(self);
    if (self->classInfo == (const ClassInfo*)&List_info ||
        self->classInfo == (const ClassInfo*)&Iterable_info) {
        it->xs = (List*)self;
    } else {
        D2C_PIN(it);
        List* copy = list_new();
        for (int i = 0; a != NULL && i < a->length; i++) darray_push(copy->data, a->items[i]);
        it->xs = copy;
    }
    it->index = -1;
    return (AnyGC*)it;
}

static String join_bracketed(const char* open, const char* close, DArray* a, DArray* kv);
static String iterable_to_string(AnyGC* self) {
    return join_bracketed("(", ")", ((List*)self)->data, NULL);
}

#define D2C_LIST_SLOTS(to_string) \
    .destroy = gc_destroy_free, .gcMark = list_gc_mark, \
    .get_length = list_len, .get_isEmpty = list_is_empty, .get_isNotEmpty = list_is_not_empty, \
    .toString = to_string, .contains = list_contains_vt, .get_iterator = list_get_iterator, \
    .get_first = list_first, .get_last = list_last, .add = list_add_vt, \
    .removeAt = list_remove_at, .remove = list_remove_vt, .indexOf = list_index_of, .forEach = list_foreach, \
    .where = list_where, .map = list_map, .reduce = list_reduce, .toList = list_to_list, \
    .toSet = list_to_set, .plus = list_plus, .clear = list_clear_vt, .elementAt = list_element_at, \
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

D2C_CONST ListClassInfo Iterable_info = {
    .typeId = 3, .typeName = "Iterable", D2C_LIST_SLOTS(iterable_to_string),
};

D2C_CONST ListClassInfo List_info = {
    .typeId = 3, .typeName = "List", D2C_LIST_SLOTS(list_to_string),
};

static int64_t set_len(AnyGC* self) {
    Set* s = (Set*)self;
    return s->data ? s->data->length : 0;
}
static bool set_empty(AnyGC* self) { return set_len(self) == 0; }
static bool set_not_empty(AnyGC* self) { return !set_empty(self); }
int set_length(const Set* s) { return s != NULL && s->data != NULL ? s->data->length : 0; }

bool set_contains(const Set* s, DVal want) {
    if (s == NULL || s->data == NULL) return false;
    for (int i = 0; i < s->data->length; i++) if (dval_eq(s->data->items[i], want)) return true;
    return false;
}
bool set_add(Set* s, DVal v) {
    if (s == NULL || s->data == NULL) return false;
    if (set_contains(s, v)) return false;
    darray_push(s->data, v);
    return true;
}
bool set_remove(Set* s, DVal want) {
    if (s == NULL || s->data == NULL) return false;
    for (int i = 0; i < s->data->length; i++) {
        if (!dval_eq(s->data->items[i], want)) continue;
        for (int j = i; j < s->data->length - 1; j++) s->data->items[j] = s->data->items[j + 1];
        s->data->length--;
        return true;
    }
    return false;
}
void set_clear(Set* s) {
    if (s != NULL && s->data != NULL) s->data->length = 0;
}

static bool set_contains_vt(AnyGC* self, AnyGC* v) { return set_contains((Set*)self, unbox_val(v)); }
static bool set_add_vt(AnyGC* self, AnyGC* v) { return set_add((Set*)self, unbox_val(v)); }
static bool set_remove_vt(AnyGC* self, AnyGC* v) { return set_remove((Set*)self, unbox_val(v)); }
static AnyGC* set_combine(AnyGC* a, AnyGC* b, int mode) {
    /* 0 union, 1 intersection, 2 difference */
    Set* out = set_new();
    Set* sa = (Set*)a;
    Set* sb = (Set*)b;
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
    Set* s = (Set*)self;
    for (int i = 0; i < s->data->length; i++) call1(fn, box_val(s->data->items[i]));
}
/* 拼接 "<open>a, b<close>"；kv 非空时按 "k: v" 成对输出。 */
static String join_bracketed(const char* open, const char* close, DArray* a, DArray* kv) {
    int n = a == NULL ? 0 : a->length;
    int per = kv != NULL ? 4 : 2;
    String* parts = (String*)d2c_xalloc(sizeof(String) * (size_t)(per * n + 2));
    String comma = string_lit(", "), colon = string_lit(": ");
    int k = 0;
    parts[k++] = string_lit(open);
    for (int i = 0; i < n; i++) {
        if (i) parts[k++] = comma;
        parts[k++] = dval_as_str(a->items[i]);
        if (kv != NULL) {
            parts[k++] = colon;
            parts[k++] = dval_as_str(kv->items[i]);
        }
    }
    parts[k++] = string_lit(close);
    String out = dstr_join(k, parts);
    d2c_free(parts);
    return out;
}

static void set_gc_mark(AnyGC* obj, int flag) {
    Set* s = (Set*)obj;
    if (s->data != NULL) d2c_mark_child((AnyGC*)s->data, flag);
}
static String set_to_string(AnyGC* self) { return join_bracketed("{", "}", ((Set*)self)->data, NULL); }
static AnyGC* set_first(AnyGC* self) {
    Set* s = (Set*)self;
    if (s->data->length == 0) d2c_no_element();
    return box_val(s->data->items[0]);
}
static AnyGC* set_last(AnyGC* self) {
    Set* s = (Set*)self;
    if (s->data->length == 0) d2c_no_element();
    return box_val(s->data->items[s->data->length - 1]);
}
static AnyGC* set_single(AnyGC* self) {
    Set* s = (Set*)self;
    if (s->data->length == 0) d2c_no_element();
    if (s->data->length > 1) dart_throw_kind(DART_EX_STATE, string_lit("Too many elements"));
    return box_val(s->data->items[0]);
}
static void set_add_all(AnyGC* self, AnyGC* other) {
    DArray* b = iter_items(other);
    if (b == NULL) return;
    int n = b->length;
    for (int i = 0; i < n; i++) set_add_vt(self, box_val(b->items[i]));
}
static bool set_contains_all(AnyGC* self, AnyGC* other) {
    DArray* b = iter_items(other);
    for (int i = 0; b != NULL && i < b->length; i++) if (!set_contains_vt(self, box_val(b->items[i]))) return false;
    return true;
}
static void set_clear_vt(AnyGC* self) { set_clear((Set*)self); }
static AnyGC* set_where(AnyGC* self, AnyGC* pred) {
    Set* s = (Set*)self;
    List* out = list_new();
    for (int i = 0; i < s->data->length; i++)
        if (truthy(call1(pred, box_val(s->data->items[i])))) darray_push(out->data, s->data->items[i]);
    return as_iterable((AnyGC*)out);
}
static AnyGC* set_to_list(AnyGC* self) {
    Set* s = (Set*)self;
    List* out = list_new();
    for (int i = 0; i < s->data->length; i++) darray_push(out->data, s->data->items[i]);
    return (AnyGC*)out;
}
static AnyGC* set_lookup(AnyGC* self, AnyGC* v) {
    Set* s = (Set*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < s->data->length; i++) if (dval_eq(s->data->items[i], want)) return box_val(s->data->items[i]);
    return NULL;
}
static void set_filter_in_place(AnyGC* self, AnyGC* pred, bool keep_matches) {
    DArray* a = ((Set*)self)->data;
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
    Set* out = set_new();
    D2C_PIN(out);
    DArray* a = ((List*)self)->data;
    for (int i = 0; i < a->length; i++) set_add_vt((AnyGC*)out, box_val(a->items[i]));
    return (AnyGC*)out;
}

D2C_CONST SetClassInfo Set_info = {
    .typeId = 7, .typeName = "Set", .destroy = gc_destroy_free, .gcMark = set_gc_mark,
    .get_length = set_len, .get_isEmpty = set_empty, .get_isNotEmpty = set_not_empty,
    .toString = set_to_string, .contains = set_contains_vt, .get_iterator = list_get_iterator,
    .get_first = set_first, .get_last = set_last, .get_single = set_single,
    .add = set_add_vt, .addAll = set_add_all, .remove = set_remove_vt, .containsAll = set_contains_all,
    .clear = set_clear_vt, .forEach = set_foreach, .where = set_where,
    .unionSet = set_union, .intersection = set_inter, .difference = set_diff,
    .toList = set_to_list, .lookup = set_lookup, .removeWhere = set_remove_where,
    .retainWhere = set_retain_where, .any_ = list_any, .every_ = list_every,
};

static int64_t map_len(AnyGC* self) { return ((Map*)self)->keys->length; }
static bool map_empty(AnyGC* self) { return map_len(self) == 0; }
static bool map_not_empty(AnyGC* self) { return !map_empty(self); }
static bool map_contains_key(AnyGC* self, AnyGC* key) {
    return dmap_find((Map*)self, unbox_val(key)) >= 0;
}
static bool map_contains_value(AnyGC* self, AnyGC* v) {
    Map* m = (Map*)self;
    DVal want = unbox_val(v);
    for (int i = 0; i < m->values->length; i++) if (dval_eq(m->values->items[i], want)) return true;
    return false;
}
static AnyGC* map_remove(AnyGC* self, AnyGC* key) {
    Map* m = (Map*)self;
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
    Map* m = (Map*)self;
    List* xs = list_new();
    for (int i = 0; i < m->keys->length; i++) darray_push(xs->data, m->keys->items[i]);
    return as_iterable((AnyGC*)xs);
}
static AnyGC* map_values(AnyGC* self) {
    Map* m = (Map*)self;
    List* xs = list_new();
    for (int i = 0; i < m->values->length; i++) darray_push(xs->data, m->values->items[i]);
    return as_iterable((AnyGC*)xs);
}
static void map_foreach(AnyGC* self, AnyGC* fn) {
    Map* m = (Map*)self;
    for (int i = 0; i < m->keys->length; i++)
        call2(fn, box_val(m->keys->items[i]), box_val(m->values->items[i]));
}
static String map_to_string(AnyGC* self) {
    Map* m = (Map*)self;
    return join_bracketed("{", "}", m->keys, m->values);
}
int map_length(const Map* m) { return m != NULL && m->keys != NULL ? m->keys->length : 0; }

void map_clear(Map* m) {
    if (m == NULL) return;
    if (m->keys != NULL) m->keys->length = 0;
    if (m->values != NULL) m->values->length = 0;
    d2c_free(m->slots);
    m->slots = NULL;
    m->slotCap = 0;
    m->slotLive = 0;
}
static void map_clear_vt(AnyGC* self) { map_clear((Map*)self); }
static void map_add_all(AnyGC* self, AnyGC* other) {
    if (other == NULL || other->classInfo != (const ClassInfo*)&Map_info) return;
    Map* src = (Map*)other;
    int n = src->keys->length;
    for (int i = 0; i < n; i++) map_set_value((Map*)self, src->keys->items[i], src->values->items[i]);
}
static AnyGC* map_put_if_absent(AnyGC* self, AnyGC* key, AnyGC* if_absent) {
    Map* m = (Map*)self;
    DVal k = unbox_val(key);
    int i = dmap_find(m, k);
    if (i >= 0) return box_val(m->values->items[i]);
    AnyGC* v = d2c_call0(if_absent);
    map_set_value(m, k, unbox_val(v));
    return v;
}
static AnyGC* map_entries(AnyGC* self) {
    Map* m = (Map*)self;
    List* out = list_new();
    D2C_PIN(out);
    for (int i = 0; i < m->keys->length; i++)
        darray_push(out->data, dval_obj((AnyGC*)map_entry_new(m->keys->items[i], m->values->items[i])));
    return (AnyGC*)out;
}
static AnyGC* map_map(AnyGC* self, AnyGC* fn) {
    Map* m = (Map*)self;
    Map* out = map_new();
    D2C_PIN(out);
    for (int i = 0; i < m->keys->length; i++) {
        AnyGC* r = call2(fn, box_val(m->keys->items[i]), box_val(m->values->items[i]));
        if (r == NULL || r->classInfo != &MapEntry_info) continue;
        map_set_value(out, ((MapEntry*)r)->key, ((MapEntry*)r)->value);
    }
    return (AnyGC*)out;
}

static void map_gc_mark(AnyGC* obj, int flag) {
    Map* m = (Map*)obj;
    if (m->keys != NULL) d2c_mark_child((AnyGC*)m->keys, flag);
    if (m->values != NULL) d2c_mark_child((AnyGC*)m->values, flag);
}
static void map_destroy(AnyGC* obj) {
    Map* m = (Map*)obj;
    d2c_free(m->slots);
    m->slots = NULL;
    m->slotCap = 0;
    m->slotLive = 0;
}

D2C_CONST MapClassInfo Map_info = {
    .typeId = 8, .typeName = "Map", .destroy = map_destroy, .gcMark = map_gc_mark,
    .get_length = map_len, .get_isEmpty = map_empty, .get_isNotEmpty = map_not_empty,
    .toString = map_to_string,
    .containsKey = map_contains_key, .containsValue = map_contains_value, .remove = map_remove,
    .forEach = map_foreach, .get_keys = map_keys, .get_values = map_values,
    .clear = map_clear_vt, .addAll = map_add_all, .putIfAbsent = map_put_if_absent,
    .get_entries = map_entries, .map = map_map,
};

static void map_entry_gc_mark(AnyGC* obj, int flag) {
    MapEntry* e = (MapEntry*)obj;
    d2c_mark_dval(e->key, flag);
    d2c_mark_dval(e->value, flag);
}
static String map_entry_to_string(AnyGC* obj) {
    MapEntry* e = (MapEntry*)obj;
    String parts[5] = {string_lit("MapEntry("), dval_as_str(e->key), string_lit(": "), dval_as_str(e->value), string_lit(")")};
    return dstr_join(5, parts);
}
D2C_CONST ClassInfo MapEntry_info = {
    .typeId = 9, .typeName = "MapEntry", .destroy = gc_destroy_free, .gcMark = map_entry_gc_mark,
    .toString = map_entry_to_string,
};
D2C_CONST ClassInfo IntBox_info = {.typeId = 10, .typeName = "IntBox", .destroy = gc_destroy_free};

int g_ex_kind = DART_EX_NONE;
String g_ex_msg;
DExFrame* g_ex_frame = NULL;

String d2c_ex_text(void) {
    static const char* const prefix[] = {
        "", "Bad state: ", "Invalid argument(s): ", "RangeError: ", "FormatException: ", "",
    };
    int k = g_ex_kind;
    if (k < 0 || k > DART_EX_GENERIC || prefix[k][0] == '\0') return g_ex_msg;
    return string_plus_impl(string_lit(prefix[k]), g_ex_msg);
}

D2C_NORETURN D2C_COLD void dart_throw_kind(int kind, String msg) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = NULL;
    dart_rethrow();
}

D2C_NORETURN void dart_throw_obj(AnyGC* obj) {
    String text = d2c_obj_to_string(obj);
    g_ex_kind = DART_EX_GENERIC;
    g_ex_msg = text;
    g_ex_obj = obj;
    dart_rethrow();
}

AnyGC* d2c_ex_object(void) { return g_ex_obj; }

static String d2c_ex_text_of(int kind, String msg) {
    int saved_kind = g_ex_kind;
    String saved_msg = g_ex_msg;
    g_ex_kind = kind;
    g_ex_msg = msg;
    String text = d2c_ex_text();
    g_ex_kind = saved_kind;
    g_ex_msg = saved_msg;
    return text;
}

static String dart_exception_box_to_string(AnyGC* obj) {
    DartExceptionBox* b = (DartExceptionBox*)obj;
    return d2c_ex_text_of(b->value.kind, b->value.message);
}

static const ClassInfo DartExceptionBox_info = {
    .typeName = "Exception", .destroy = gc_destroy_free, .toString = dart_exception_box_to_string,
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
    if (error == NULL) dart_throw_kind(DART_EX_GENERIC, string_lit("async error"));
    if (error->classInfo == &DBoxStr_classInfo || error->classInfo == &StringBox_classInfo)
        dart_throw_kind(DART_EX_GENERIC, ((StringBox*)error)->value);
    dart_throw_obj(error);
}

D2C_NORETURN void d2c_rethrow_saved(int kind, String msg, AnyGC* obj) {
    g_ex_kind = kind;
    g_ex_msg = msg;
    g_ex_obj = obj;
    dart_rethrow();
}

D2C_NORETURN D2C_COLD void dart_rethrow(void) {
    if (g_ex_frame) {
        if (g_ex_frame->pins < d2c_pin_n) d2c_pin_n = g_ex_frame->pins;
        longjmp(g_ex_frame->buf, 1);
    }
    d2c_fatal("Unhandled exception:\n", string_chars(d2c_ex_text()));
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

static String g_trace;

String d2c_trace_get(void) { return g_trace; }
void d2c_trace_set(String s) { g_trace = s; }

