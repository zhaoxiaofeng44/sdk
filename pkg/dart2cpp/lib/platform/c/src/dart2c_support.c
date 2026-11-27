/* dart2c_support.c — List.generate、迭代器、DateTime、fromEntries。
 * 由 dart2c.c 包含，不是独立翻译单元。 */
Promise* promise_resolved_impl(AnyGC* value) {
    Promise* p = promise_new();
    promise_complete(p, value);
    return p;
}

List* list_generate(int64_t count, AnyGC* gen) {
    List* xs = list_new();
    DFn* fn = (DFn*)gen;
    for (int64_t i = 0; i < count; i++) {
        AnyGC* boxed = NULL;
        if (fn != NULL && fn->fnPtr != NULL) {
            boxed = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)(gen, _box_i64_impl(i));
        }
        list_add_value(xs, boxed == NULL ? dval_null() : unbox_val(boxed));
    }
    return xs;
}

bool iterator_move_next(AnyGC* it) {
    DIter* d = (DIter*)it;
    if (d == NULL || d->base.classInfo != &DIter_info) return false;
    if (d->xs == NULL || d->xs->data == NULL) return false;
    if (d->index + 1 >= d->xs->data->length) return false;
    d->index++;
    return true;
}
AnyGC* iterator_current(AnyGC* it) {
    DIter* d = (DIter*)it;
    if (d == NULL || d->base.classInfo != &DIter_info) return NULL;
    if (d->xs == NULL || d->xs->data == NULL) return NULL;
    if (d->index < 0 || d->index >= d->xs->data->length) return NULL;
    return box_val(d->xs->data->items[d->index]);
}
/* ClassInfo 约定（生成代码按此填写）：
 *   parent   — 真实超类的 ClassInfo；适配器里则是它所代表的接口。
 *   inherits — 本类视图链：本类自身，再是每个（传递）接口的适配器
 *              （布局同接口、槽位指向本类实现）和混入的 ClassInfo。
 * 超类与子类前缀布局一致，所以按超类调用直接用对象自己的 ClassInfo。 */
const ClassInfo* _iface_adapter(AnyGC* obj, const ClassInfo* iface) {
    if (obj == NULL) return NULL;
    const ClassInfo* ci = obj->classInfo;
    if (ci == NULL || iface == NULL || ci == iface) return ci;
    for (const InheritNode* n = ci->inherits; n != NULL; n = n->next) {
        const ClassInfo* v = n->info;
        if (v != NULL && v != ci && (v == iface || v->parent == iface)) return v;
    }
    return ci;
}

bool d2c_ci_is(const ClassInfo* ci, const ClassInfo* target) {
    if (target == NULL) return false;
    for (const ClassInfo* c = ci; c != NULL; c = c->parent) {
        if (c == target || (c->typeId == target->typeId && c->typeId != 0)) return true;
        for (const InheritNode* n = c->inherits; n != NULL; n = n->next) {
            const ClassInfo* v = n->info;
            if (v == NULL || v == c) continue;
            if (v == target || v->parent == target) return true;
        }
    }
    return false;
}
bool d2c_is_class_ptr(const void* p, const ClassInfo* target, bool allow_null) {
    if (p == NULL) return allow_null;
    return d2c_ci_is(((const AnyGC*)p)->classInfo, target);
}
bool d2c_is_class_dval(DVal v, const ClassInfo* target, bool allow_null) {
    if (v.kind == 0) return allow_null;
    return v.kind == 5 && d2c_is_class_ptr(v.as.obj, target, allow_null);
}

static bool d2c_kind_matches(DVal v, int kind, bool allow_null) {
    switch (v.kind) {
        case 0: return allow_null;
        case 1: return kind == D2C_IS_INT || kind == D2C_IS_NUM;
        case 2: return kind == D2C_IS_DOUBLE || kind == D2C_IS_NUM;
        case 3: return kind == D2C_IS_BOOL;
        case 4: return kind == D2C_IS_STRING;
        default: break;
    }
    const ClassInfo* ci = v.as.obj == NULL ? NULL : v.as.obj->classInfo;
    if (ci == NULL) return allow_null;
    switch (kind) {
        case D2C_IS_LIST: return ci == (const ClassInfo*)&List_info;
        case D2C_IS_SET: return ci == (const ClassInfo*)&Set_info;
        case D2C_IS_MAP: return ci == (const ClassInfo*)&Map_info;
        default: return false;
    }
}
bool d2c_is_kind_dval(DVal v, int kind, bool allow_null) {
    if (v.kind == 5 && v.as.obj != NULL) v = unbox_val(v.as.obj);
    return d2c_kind_matches(v, kind, allow_null);
}
bool d2c_is_kind_ptr(const void* p, int kind, bool allow_null) {
    if (p == NULL) return allow_null;
    return d2c_kind_matches(unbox_val((AnyGC*)p), kind, allow_null);
}
void d2c_listen_value(Promise* p, AnyGC* cb);

Promise* _promise_then_call(AnyGC* promise, AnyGC* onValue) {
    Promise* src = (Promise*)promise;
    if (src == NULL) return NULL;
    if (!src->done && !src->failed) {
        d2c_listen_value(src, onValue);
        return src;
    }
    if (src->failed) {
        Promise* n = promise_new();
        n->failed = 1;
        n->done = 1;
        n->error = src->error;
        n->errorObj = src->errorObj;
        return n;
    }
    if (!src->done || onValue == NULL) return src;
    DFn* fn = (DFn*)onValue;
    if (fn->fnPtr == NULL) return src;
    AnyGC* result = ((AnyGC*(*)(AnyGC*, AnyGC*))fn->fnPtr)(onValue, box_val(src->value));
    if (result != NULL && result->classInfo == &Promise_info) return (Promise*)result;
    Promise* n = promise_new();
    promise_complete(n, result);
    return n;
}
AnyGC* stream_to_list_promise(AnyGC* stream) {
    if (stream != NULL && stream->classInfo == &Promise_info) return stream;
    Promise* p = promise_new();
    promise_complete(p, stream);
    return (AnyGC*)p;
}
DateTime* date_time_now(void) {
    DateTime* d = (DateTime*)gc_alloc(sizeof(DateTime), NULL);
    if (d == NULL) return NULL;
    d->micros = d2c_platform_time_us();
    return d;
}
String string_from_char_codes(AnyGC* list) {
    List* xs = (List*)list;
    if (xs == NULL || xs->data == NULL || xs->data->length <= 0) return string_lit("");
    int n = xs->data->length;
    char* buf = (char*)d2c_xalloc((size_t)n);
    if (buf == NULL) return string_lit("");
    for (int i = 0; i < n; i++) buf[i] = (char)dval_as_i64(xs->data->items[i]);
    String s = dstr_intern(buf, (size_t)n);
    d2c_free(buf);
    return s;
}
void string_buffer_writeln(StringBuffer* sb, String value) {
    string_buffer_write(sb, value);
    string_buffer_write(sb, string_lit("\n"));
}
int64_t duration_ticks(int64_t ms) {
    int64_t t = (ms >= 0) ? (ms + 9) / 10 : ms / 10;
    if (t < 1) return 1;
    if (t > 100000) return 100000;
    return t;
}
Duration* duration_milliseconds(int64_t ms) {
    Duration* d = (Duration*)gc_alloc(sizeof(Duration), NULL);
    if (d == NULL) return NULL;
    d->micros = ms * 1000;
    return d;
}
Map* map_from_entries(AnyGC* entries) {
    List* xs = (List*)entries;
    Map* m = map_new();
    if (xs == NULL || xs->data == NULL) return m;
    for (int i = 0; i < xs->data->length; i++) {
        if (xs->data->items[i].kind != 5 || xs->data->items[i].as.obj == NULL) continue;
        MapEntry* en = (MapEntry*)xs->data->items[i].as.obj;
        darray_push(m->keys, en->key);
        darray_push(m->values, en->value);
        dmap_index_new(m, m->keys->length - 1);
    }
    return m;
}
