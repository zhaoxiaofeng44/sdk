// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_HELPERS_H
#define DART2CPP_HELPERS_H

#include "dart2cpp_async.h"
#include "dart2cpp_string_ops.h"

// ============================================================================
// Utility functions for collection operations
// ============================================================================

template<typename T>
List<T>* unmodifiable(List<T>* source) {
    return of(source);
}

template<typename T>
List<T>* of(List<T>* source) {
    if (!source) return GC::allocateLocal(new List<T>());
    return List<T>::from(source);
}

template<typename K, typename V>
Map<K, V>* of(Map<K, V>* source) {
    if (!source) return GC::allocateLocal(new Map<K, V>());
    auto* result = GC::allocateLocal(new Map<K, V>());
    for (int i = 0; i < source->_keys->_storage.size(); i++) {
        result->_keys->_storage.push_back(source->_keys->_storage[i]);
        result->_values->_storage.push_back(source->_values->_storage[i]);
    }
    return result;
}

template<typename T>
Set<T>* of(Set<T>* source) {
    if (!source) return GC::allocateLocal(new Set<T>());
    auto* result = GC::allocateLocal(new Set<T>());
    for (int i = 0; i < source->_data->_storage.size(); i++) {
        result->_data->_storage.push_back(source->_data->_storage[i]);
    }
    return result;
}

template<typename K, typename V>
Map<K, V>* fromEntries(List<MapEntry<K, V>*>* entries) {
    if (!entries) return Map<K, V>::empty();
    return Map<K, V>::fromEntries(entries);
}


// StreamValue - wrapper struct for Stream (simplified as List)
template<typename T>
struct StreamValueClassInfo : ClassInfo {
    AnyGC*(*toList)(AnyGC*) = nullptr;
    AnyGC*(*map)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*where)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*fold)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    constexpr StreamValueClassInfo();
};

template<typename T>
struct StreamValue : AnyGC {
    List<T>* data;
    static const StreamValueClassInfo<T> _classInfo;

    StreamValue() : data(GC::allocateLocal(new List<T>())) { AnyGC::_classInfo = &StreamValue::_classInfo; }
    StreamValue(List<T>* d) : data(d) { AnyGC::_classInfo = &StreamValue::_classInfo; }

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* s = static_cast<StreamValue*>(self);
        if (s->data) _gcEdge(s->data, flag);
    }

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toList(AnyGC* self) {
        return static_cast<AnyGC*>(static_cast<StreamValue*>(self)->data);
    }
    static AnyGC* _vptr_map(AnyGC* self, AnyGC* func) {
        auto* s = static_cast<StreamValue*>(self);
        auto* tf = static_cast<TypeFunction1<AnyGC*, T>*>(func);
        auto* mapped = GC::allocateLocal(new List<AnyGC*>());
        for (int i = 0; i < s->data->_data->_storage.size(); i++) {
            mapped->_data->_storage.push_back(dynAs<AnyGC*>(tf->fnPtr(tf, _boxElem(s->data->_data->_storage[i]))));
        }
        return static_cast<AnyGC*>(GC::allocateLocal(new StreamValue<AnyGC*>(mapped)));
    }
    static AnyGC* _vptr_where(AnyGC* self, AnyGC* test) {
        auto* s = static_cast<StreamValue*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        auto* filtered = GC::allocateLocal(new List<T>());
        for (int i = 0; i < s->data->_data->_storage.size(); i++) {
            if (_predApply(tf, s->data->_data->_storage[i])) {
                filtered->_data->_storage.push_back(s->data->_data->_storage[i]);
            }
        }
        return static_cast<AnyGC*>(GC::allocateLocal(new StreamValue<T>(filtered)));
    }
    static AnyGC* _vptr_fold(AnyGC* self, AnyGC* initial, AnyGC* combine) {
        auto* s = static_cast<StreamValue*>(self);
        auto* cmp = static_cast<TypeFunction2<AnyGC*, AnyGC*, T>*>(combine);
        AnyGC* value = initial;
        for (int i = 0; i < s->data->_data->_storage.size(); i++) {
            value = cmp->fnPtr(cmp, value, _boxElem(s->data->_data->_storage[i]));
        }
        return value;
    }
};

// Static member definition
template<typename T>
constexpr StreamValueClassInfo<T>::StreamValueClassInfo() {
    typeId = dart2cpp_type_id("Stream");
    typeName = "Stream";
    destroy = &_gcDestroy<StreamValue<T>>;
    gcMark = &StreamValue<T>::_gcMark_impl;
    toList = &StreamValue<T>::_vptr_toList;
    map = &StreamValue<T>::_vptr_map;
    where = &StreamValue<T>::_vptr_where;
    fold = &StreamValue<T>::_vptr_fold;
}

template<typename T>
inline constexpr StreamValueClassInfo<T> StreamValue<T>::_classInfo{};

// Free function wrappers for StreamValue — dispatch through ClassInfo
inline AnyGC* stream_to_list(AnyGC* self) {
    auto* ci = static_cast<const StreamValueClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->toList ? ci->toList(self) : nullptr;
}
inline AnyGC* stream_map(AnyGC* self, AnyGC* func) {
    auto* ci = static_cast<const StreamValueClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->map ? ci->map(self, func) : nullptr;
}
inline AnyGC* stream_where(AnyGC* self, AnyGC* test) {
    auto* ci = static_cast<const StreamValueClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->where ? ci->where(self, test) : nullptr;
}
inline AnyGC* stream_fold(AnyGC* self, AnyGC* initial, AnyGC* combine) {
    auto* ci = static_cast<const StreamValueClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->fold ? ci->fold(self, initial, combine) : nullptr;
}

// ============================================================================
// 15. 表达式辅助 — 消除生成代码中的 IIFE lambda
// ============================================================================
// （double_toStringAsFixed / double_toStringAsPrecision 见第 11 节）

/// list_filled — Dart List.filled(count, value)
template<typename T>
inline List<T>* list_filled(int64_t count, T value) {
    auto* list = new List<T>();
    list->_data->_storage.reserve(static_cast<int>(count));
    for (int64_t i = 0; i < count; i++) list->_data->_storage.push_back(value);
    return GC::allocateLocal(list);
}

/// list_generated — Dart List.generate(count, generator)
template<typename T>
inline List<T>* list_generated(int64_t count, TypeFunction* gen) {
    return List<T>::generate(static_cast<int>(count), static_cast<TypeFunction1<T, int64_t>*>(gen));
}

/// mapOf — Map 字面量构造（花括号初始化列表保证从左到右求值）
template<typename K, typename V>
inline Map<K, V>* mapOf(std::initializer_list<MapEntry<K, V>*> entries) {
    auto* m = new Map<K, V>();
    for (auto* e : entries) { if (e) m->set(e->key, e->value); }
    return GC::allocateLocal(m);
}

/// dart_compareTo — compareTo 的指针/值类型统一分派
template<typename T, typename U>
inline int64_t dart_compareTo(const T& a, const U& b) {
    if constexpr (std::is_pointer_v<T>) {
        auto* gc = static_cast<AnyGC*>(a);
        if (gc && gc->_classInfo && gc->_classInfo->compareTo) {
            return gc->_classInfo->compareTo(gc, _boxElem(b));
        }
        return 0;
    } else {
        return (a > b ? 1LL : (a < b ? -1LL : 0LL));
    }
}

/// to_string_boxed — toString 的指针/值类型统一分派（返回装箱结果）
template<typename T>
inline AnyGC* to_string_boxed(const T& v) {
    if constexpr (std::is_pointer_v<T>) {
        auto* gc = static_cast<AnyGC*>(v);
        if (gc && gc->_classInfo && gc->_classInfo->toString) {
            return gc->_classInfo->toString(gc);
        }
        return gc;
    } else {
        return _box(dart_str(v));
    }
}

/// stream_to_list_promise — Stream.toList() → 已完成的 Promise<List<T>>
template<typename T>
inline Promise<List<T>*>* stream_to_list_promise(AnyGC* stream) {
    auto* promise = GC::allocateLocal(new Promise<List<T>*>());
    promise_complete(promise, _box(stream_to_list(stream)));
    return promise;
}

/// _tupleToStr — 从已构造的 tuple 生成 "(a, b, c)" 显示串
template<typename Tuple, size_t... I>
inline string _tupleToStr(const Tuple& t, std::index_sequence<I...>) {
    std::ostringstream oss;
    oss << "(";
    size_t i = 0;
    (void)(int[]){0, ((oss << (i++ ? ", " : "") << _toStr(std::get<I>(t))), 0)...};
    oss << ")";
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

/// makeTupleBox — Dart Record 字面量装箱（替代生成代码中的 tuple IIFE）。
/// 先构造 tuple 再从 tuple 生成显示串，保证每个实参只求值一次。
template<typename... Ts>
inline TupleBox* makeTupleBox(Ts&&... elems) {
    auto* t = new std::tuple<std::decay_t<Ts>...>(std::forward<Ts>(elems)...);
    string str = _tupleToStr(*t, std::index_sequence_for<Ts...>{});
    return GC::allocateLocal(new TupleBox(t, str));
}

/// listCopiedFrom — 按元素拷贝列表（目标/源元素类型可不同，隐式转换）
template<typename Dst, typename Src>
inline List<Dst>* listCopiedFrom(List<Src>* src) {
    auto* dst = new List<Dst>();
    if (src) {
        dst->_data->_storage.reserve(src->_data->_storage.size());
        for (size_t i = 0; i < src->_data->_storage.size(); i++) {
            dst->_data->_storage.push_back(src->_data->_storage[i]);
        }
    }
    return GC::allocateLocal(dst);
}

/// setCopiedFrom — 按元素拷贝为集合（不去重，与原 IIFE 语义一致）
template<typename Dst, typename Src>
inline Set<Dst>* setCopiedFrom(List<Src>* src) {
    auto* dst = new Set<Dst>();
    if (src) {
        dst->_data->_storage.reserve(src->_data->_storage.size());
        for (size_t i = 0; i < src->_data->_storage.size(); i++) {
            dst->_data->_storage.push_back(src->_data->_storage[i]);
        }
    }
    return GC::allocateLocal(dst);
}

#endif  // DART2CPP_HELPERS_H
