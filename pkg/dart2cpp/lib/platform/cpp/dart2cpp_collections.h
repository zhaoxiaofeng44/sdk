// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_COLLECTIONS_H
#define DART2CPP_COLLECTIONS_H

#include "dart2cpp_box.h"

// ============================================================================
// 7. 静态集合 — MapEntry / Array / List / Map / Set
// ============================================================================

// ── MapEntry<K,V> ──

// 前向声明
template<typename T> struct List;
template<typename T> struct Set;
template<typename K, typename V> struct Map;
template<typename K, typename V> struct MapEntry;

template<typename T>
struct _isMapEntry : std::false_type {};
template<typename K, typename V>
struct _isMapEntry<MapEntry<K, V>> : std::true_type {};
template<typename K, typename V>
struct _isMapEntry<MapEntry<K, V>*> : std::true_type {};

// ClassInfo subclass forward declarations (constructor bodies defined after structs)
template<typename T> struct ArrayClassInfo : ClassInfo {
    constexpr ArrayClassInfo();
    void(*add)(AnyGC*, AnyGC*) = nullptr;
    void(*insert)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*removeAt)(AnyGC*, AnyGC*) = nullptr;
    bool(*remove)(AnyGC*, AnyGC*) = nullptr;
    int64_t(*indexOf)(AnyGC*, AnyGC*) = nullptr;
    void(*clear)(AnyGC*) = nullptr;
};
template<typename T> struct IteratorClassInfo : ClassInfo {
    constexpr IteratorClassInfo();
    bool(*moveNext)(AnyGC*) = nullptr;
    AnyGC*(*current)(AnyGC*) = nullptr;
    void(*reset)(AnyGC*) = nullptr;
};
template<typename T> struct ListClassInfo : ClassInfo {
    constexpr ListClassInfo();
    // List-specific getters
    AnyGC*(*get_first)(AnyGC*) = nullptr;
    AnyGC*(*get_last)(AnyGC*) = nullptr;
    AnyGC*(*get_single)(AnyGC*) = nullptr;
    AnyGC*(*get_reversed)(AnyGC*) = nullptr;
    // List-specific methods
    void(*add)(AnyGC*, AnyGC*) = nullptr;
    void(*addAll)(AnyGC*, AnyGC*) = nullptr;
    void(*insert)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*insertAll)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*removeAt)(AnyGC*, AnyGC*) = nullptr;
    bool(*remove)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*removeLast)(AnyGC*) = nullptr;
    void(*removeWhere)(AnyGC*, AnyGC*) = nullptr;
    void(*retainWhere)(AnyGC*, AnyGC*) = nullptr;
    void(*removeRange)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*fillRange)(AnyGC*, AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*clear)(AnyGC*) = nullptr;
    void(*sort)(AnyGC*, AnyGC*) = nullptr;
    int64_t(*indexOf)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    int64_t(*indexWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    int64_t(*lastIndexWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*forEach)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*where)(AnyGC*, AnyGC*) = nullptr;
    bool(*any_)(AnyGC*, AnyGC*) = nullptr;
    bool(*every_)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*firstWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*lastWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*singleWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*reduce)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*take)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*skip)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*takeWhile)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*skipWhile)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*sublist)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*getRange)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*join)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*toList)(AnyGC*) = nullptr;
    AnyGC*(*toSet)(AnyGC*) = nullptr;
    AnyGC*(*followedBy)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*asMap)(AnyGC*) = nullptr;
    AnyGC*(*plus)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*elementAt)(AnyGC*, AnyGC*) = nullptr;
    // Template method fields (dispatch with AnyGC* as R, emitter casts result)
    AnyGC*(*map)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*expand)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*cast_)(AnyGC*) = nullptr;
    AnyGC*(*fold)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*whereType)(AnyGC*) = nullptr;
};
template<typename T> struct SetClassInfo : ClassInfo {
    constexpr SetClassInfo();
    // Set-specific getters
    AnyGC*(*get_first)(AnyGC*) = nullptr;
    AnyGC*(*get_last)(AnyGC*) = nullptr;
    AnyGC*(*get_single)(AnyGC*) = nullptr;
    // Set-specific methods
    bool(*add)(AnyGC*, AnyGC*) = nullptr;
    void(*addAll)(AnyGC*, AnyGC*) = nullptr;
    bool(*remove)(AnyGC*, AnyGC*) = nullptr;
    bool(*containsAll)(AnyGC*, AnyGC*) = nullptr;
    void(*removeWhere)(AnyGC*, AnyGC*) = nullptr;
    void(*retainWhere)(AnyGC*, AnyGC*) = nullptr;
    void(*clear)(AnyGC*) = nullptr;
    AnyGC*(*lookup)(AnyGC*, AnyGC*) = nullptr;
    void(*forEach)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*where)(AnyGC*, AnyGC*) = nullptr;
    bool(*any_)(AnyGC*, AnyGC*) = nullptr;
    bool(*every_)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*firstWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*lastWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*singleWhere)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*reduce)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*unionSet)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*intersection)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*difference)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*toList)(AnyGC*) = nullptr;
    AnyGC*(*toSet)(AnyGC*) = nullptr;
    AnyGC*(*followedBy)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*take)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*skip)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*takeWhile)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*skipWhile)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*join)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*elementAt)(AnyGC*, AnyGC*) = nullptr;
    // Template method fields
    AnyGC*(*map)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*expand)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*cast_)(AnyGC*) = nullptr;
    AnyGC*(*fold)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*whereType)(AnyGC*) = nullptr;
};
template<typename K, typename V> struct MapClassInfo : ClassInfo {
    constexpr MapClassInfo();
    // Map-specific getters
    AnyGC*(*get_keys)(AnyGC*) = nullptr;
    AnyGC*(*get_values)(AnyGC*) = nullptr;
    AnyGC*(*get_entries)(AnyGC*) = nullptr;
    // Map-specific methods
    void(*put)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*remove)(AnyGC*, AnyGC*) = nullptr;
    bool(*containsValue)(AnyGC*, AnyGC*) = nullptr;
    void(*forEach)(AnyGC*, AnyGC*) = nullptr;
    void(*clear)(AnyGC*) = nullptr;
    AnyGC*(*putIfAbsent)(AnyGC*, AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*update)(AnyGC*, AnyGC*, AnyGC*, AnyGC*) = nullptr;
    void(*updateAll)(AnyGC*, AnyGC*) = nullptr;
    void(*addAll)(AnyGC*, AnyGC*) = nullptr;
    void(*addEntries)(AnyGC*, AnyGC*) = nullptr;
    void(*removeWhere)(AnyGC*, AnyGC*) = nullptr;
    // Template method fields
    AnyGC*(*map)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*cast_)(AnyGC*) = nullptr;
};

// ── DynArray<T> — self-managed dynamic array (replaces std::vector for Array storage) ──

template<typename T>
struct DynArray {
    T* _data = nullptr;
    int _size = 0;
    int _capacity = 0;

    DynArray() = default;

    DynArray(int count, const T& fill) {
        ensureCapacity(count);
        for (int i = 0; i < count; i++) push_back(fill);
    }

    DynArray(std::initializer_list<T> init) {
        ensureCapacity(static_cast<int>(init.size()));
        for (const auto& e : init) push_back(e);
    }

    template<typename Iter, typename = std::enable_if_t<!std::is_integral_v<Iter>>>
    DynArray(Iter b, Iter e) {
        for (auto it = b; it != e; ++it) push_back(*it);
    }

    // Elements are GC-managed; only free raw memory
    ~DynArray() {
        if (_data) ::operator delete(_data);
    }

    DynArray(const DynArray& other) {
        ensureCapacity(other._size);
        for (int i = 0; i < other._size; i++) push_back(other._data[i]);
    }

    DynArray& operator=(const DynArray& other) {
        if (this != &other) {
            _size = 0;
            ensureCapacity(other._size);
            for (int i = 0; i < other._size; i++) push_back(other._data[i]);
        }
        return *this;
    }

    DynArray(DynArray&& other) noexcept
        : _data(other._data), _size(other._size), _capacity(other._capacity) {
        other._data = nullptr;
        other._size = 0;
        other._capacity = 0;
    }

    DynArray& operator=(DynArray&& other) noexcept {
        if (this != &other) {
            if (_data) ::operator delete(_data);
            _data = other._data;
            _size = other._size;
            _capacity = other._capacity;
            other._data = nullptr;
            other._size = 0;
            other._capacity = 0;
        }
        return *this;
    }

    void ensureCapacity(int minCap) {
        if (minCap <= _capacity) return;
        int newCap = _capacity == 0 ? 4 : _capacity;
        while (newCap < minCap) newCap *= 2;
        T* newData = static_cast<T*>(::operator new(static_cast<size_t>(newCap) * sizeof(T)));
        for (int i = 0; i < _size; i++) {
            new (newData + i) T(std::move(_data[i]));
        }
        if (_data) ::operator delete(_data);
        _data = newData;
        _capacity = newCap;
    }

    void reserve(int n) { ensureCapacity(n); }

    void push_back(const T& v) {
        ensureCapacity(_size + 1);
        new (_data + _size) T(v);
        _size++;
    }

    void push_back(T&& v) {
        ensureCapacity(_size + 1);
        new (_data + _size) T(std::move(v));
        _size++;
    }

    void pop_back() {
        if (_size > 0) _size--;
    }

    T& operator[](size_t i) { return _data[i]; }
    const T& operator[](size_t i) const { return _data[i]; }

    T& front() { return _data[0]; }
    const T& front() const { return _data[0]; }
    T& back() { return _data[_size - 1]; }
    const T& back() const { return _data[_size - 1]; }

    T* data() { return _data; }
    const T* data() const { return _data; }

    T* begin() { return _data; }
    T* end() { return _data + _size; }
    const T* begin() const { return _data; }
    const T* end() const { return _data + _size; }

    int size() const { return _size; }
    bool empty() const { return _size == 0; }

    // Don't destroy elements — let GC reclaim AnyGC objects automatically
    void clear() { _size = 0; }

    T* insert(T* pos, const T& val) {
        int idx = static_cast<int>(pos - _data);
        ensureCapacity(_size + 1);
        if (_size > idx) {
            new (_data + _size) T(std::move(_data[_size - 1]));
            for (int i = _size - 1; i > idx; i--) {
                _data[i] = std::move(_data[i - 1]);
            }
            _data[idx] = val;
        } else {
            new (_data + idx) T(val);
        }
        _size++;
        return _data + idx;
    }

    T* erase(T* pos) {
        int idx = static_cast<int>(pos - _data);
        for (int i = idx; i < _size - 1; i++) {
            _data[i] = std::move(_data[i + 1]);
        }
        _size--;
        return _data + idx;
    }

    T* erase(T* first, T* last) {
        int start = static_cast<int>(first - _data);
        int count = static_cast<int>(last - first);
        for (int i = start; i + count < _size; i++) {
            _data[i] = std::move(_data[i + count]);
        }
        _size -= count;
        return _data + start;
    }

    // GC mark: trace AnyGC-derived pointer elements only
    void gcMark(int flag) {
        if constexpr (std::is_pointer_v<T>) {
            using Pointee = std::remove_pointer_t<T>;
            if constexpr (std::is_base_of_v<AnyGC, Pointee>) {
                for (int i = 0; i < _size; i++) {
                    if (_data[i]) _gcEdge(_data[i], flag);
                }
            }
        }
    }
};

// ── Array<T> ──

template<typename T>
struct Array : AnyGC {
    static const ArrayClassInfo<T> _classInfo;
    DynArray<T> _storage;

    Array() { AnyGC::_classInfo = &_classInfo; }
    Array(int size, T fill = T()) : _storage(size, fill) { AnyGC::_classInfo = &_classInfo; }
    Array(std::initializer_list<T> init) : _storage(init) { AnyGC::_classInfo = &_classInfo; }

    template<typename Iter>
    Array(Iter begin, Iter end) : _storage(begin, end) { AnyGC::_classInfo = &_classInfo; }

    // 从 List 构造（前向声明，实现在 List 定义之后）
    Array(List<T>* list);

    T& operator[](int64_t i) {
        if (i < 0 || static_cast<size_t>(i) >= _storage.size()) {
            char buf[80];
            snprintf(buf, sizeof(buf), "Index %lld out of range [0..%lld)",
                     static_cast<long long>(i), static_cast<long long>(_storage.size()));
            throw DartRangeError(string(buf));
        }
        return _storage[static_cast<size_t>(i)];
    }
    const T& operator[](int64_t i) const {
        if (i < 0 || static_cast<size_t>(i) >= _storage.size()) {
            char buf[80];
            snprintf(buf, sizeof(buf), "Index %lld out of range [0..%lld)",
                     static_cast<long long>(i), static_cast<long long>(_storage.size()));
            throw DartRangeError(string(buf));
        }
        return _storage[static_cast<size_t>(i)];
    }

    static void _gcMark_impl(AnyGC* self, int flag) {
        static_cast<Array*>(self)->_storage.gcMark(flag);
    }

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* arr = static_cast<Array*>(self);
        string result = "[";
        for (size_t i = 0; i < arr->_storage.size(); i++) {
            if (i > 0) result += ", ";
            result += _anyToString(_boxElem<T>(arr->_storage[i]));
        }
        result += "]";
        return _box(result);
    }
    static AnyGC* _vptr_runtimeType(AnyGC* self) {
        return _box(string("List"));
    }
    static int64_t _vptr_length(AnyGC* self) {
        return static_cast<int64_t>(static_cast<Array*>(self)->_storage.size());
    }
    static bool _vptr_isEmpty(AnyGC* self) {
        return static_cast<Array*>(self)->_storage.empty();
    }
    static bool _vptr_isNotEmpty(AnyGC* self) {
        return !static_cast<Array*>(self)->_storage.empty();
    }
    static AnyGC* _vptr_index(AnyGC* self, AnyGC* idx) {
        return _boxElem<T>(static_cast<Array*>(self)->_storage[static_cast<int>(dynAs<int64_t>(idx))]);
    }
    static void _vptr_setIndex(AnyGC* self, AnyGC* idx, AnyGC* val) {
        static_cast<Array*>(self)->_storage[static_cast<int>(dynAs<int64_t>(idx))] = _unboxElem<T>(val);
    }
    static bool _vptr_contains(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* arr = static_cast<Array*>(self);
            return std::find(arr->_storage.begin(), arr->_storage.end(), _unboxElem<T>(element)) != arr->_storage.end();
        } else {
            return false;
        }
    }
    static void _vptr_add(AnyGC* self, AnyGC* element) {
        static_cast<Array*>(self)->_storage.push_back(_unboxElem<T>(element));
    }
    static void _vptr_insert(AnyGC* self, AnyGC* idx, AnyGC* val) {
        auto* arr = static_cast<Array*>(self);
        arr->_storage.insert(arr->_storage.begin() + static_cast<int>(dynAs<int64_t>(idx)), _unboxElem<T>(val));
    }
    static AnyGC* _vptr_removeAt(AnyGC* self, AnyGC* idx) {
        auto* arr = static_cast<Array*>(self);
        int i = static_cast<int>(dynAs<int64_t>(idx));
        T val = std::move(arr->_storage[i]);
        arr->_storage.erase(arr->_storage.begin() + i);
        return _boxElem<T>(val);
    }
    static bool _vptr_remove(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* arr = static_cast<Array*>(self);
            auto it = std::find(arr->_storage.begin(), arr->_storage.end(), _unboxElem<T>(element));
            if (it == arr->_storage.end()) return false;
            arr->_storage.erase(it);
            return true;
        } else {
            return false;
        }
    }
    static int64_t _vptr_indexOf(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* arr = static_cast<Array*>(self);
            auto it = std::find(arr->_storage.begin(), arr->_storage.end(), _unboxElem<T>(element));
            if (it == arr->_storage.end()) return static_cast<int64_t>(-1);
            return static_cast<int64_t>(std::distance(arr->_storage.begin(), it));
        } else {
            return static_cast<int64_t>(-1);
        }
    }
    static void _vptr_clear(AnyGC* self) {
        static_cast<Array*>(self)->_storage.clear();
    }
};

// Free helper functions for Array operations (replacing instance methods)
template<typename T>
bool array_contains(Array<T>* arr, const T& val) {
    return std::find(arr->_storage.begin(), arr->_storage.end(), val) != arr->_storage.end();
}
template<typename T>
int array_indexOf(Array<T>* arr, const T& val) {
    auto it = std::find(arr->_storage.begin(), arr->_storage.end(), val);
    if (it == arr->_storage.end()) return -1;
    return static_cast<int>(std::distance(arr->_storage.begin(), it));
}
template<typename T>
T array_removeAt(Array<T>* arr, int index) {
    T val = std::move(arr->_storage[index]);
    arr->_storage.erase(arr->_storage.begin() + index);
    return val;
}
template<typename T>
void array_insert(Array<T>* arr, int index, const T& val) {
    arr->_storage.insert(arr->_storage.begin() + index, val);
}

template<typename T>
constexpr ArrayClassInfo<T>::ArrayClassInfo() {
    typeId = dart2cpp_type_id("Array");
    typeName = "Array";
    destroy = &_gcDestroy<Array<T>>;
    gcMark = &Array<T>::_gcMark_impl;
    toString = &Array<T>::_vptr_toString;
    get_runtimeType = &Array<T>::_vptr_runtimeType;
    get_length = &Array<T>::_vptr_length;
    index = &Array<T>::_vptr_index;
    setIndex = &Array<T>::_vptr_setIndex;
    contains = &Array<T>::_vptr_contains;
    get_isEmpty = &Array<T>::_vptr_isEmpty;
    get_isNotEmpty = &Array<T>::_vptr_isNotEmpty;
    add = &Array<T>::_vptr_add;
    insert = &Array<T>::_vptr_insert;
    removeAt = &Array<T>::_vptr_removeAt;
    remove = &Array<T>::_vptr_remove;
    indexOf = &Array<T>::_vptr_indexOf;
    clear = &Array<T>::_vptr_clear;
}

template<typename T>
inline constexpr ArrayClassInfo<T> Array<T>::_classInfo{};

// ── Iterator<T> ──

template<typename T>
struct Iterator : AnyGC {
    static const IteratorClassInfo<T> _classInfo;
    Array<T>* _data;
    int _index;

    Iterator(Array<T>* data) : _data(data), _index(0) { AnyGC::_classInfo = &_classInfo; }

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* it = static_cast<Iterator*>(self);
        if (it->_data) _gcEdge(it->_data, flag);
    }

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        return _box(string("Iterator"));
    }
    static AnyGC* _vptr_runtimeType(AnyGC* self) {
        return _box(string("Iterator"));
    }
    static bool _vptr_moveNext(AnyGC* self) {
        auto* it = static_cast<Iterator*>(self);
        it->_index++;
        return it->_index <= static_cast<int>(it->_data->_storage.size());
    }
    static AnyGC* _vptr_current(AnyGC* self) {
        auto* it = static_cast<Iterator*>(self);
        return _boxElem<T>(it->_data->_storage[it->_index - 1]);
    }
    static void _vptr_reset(AnyGC* self) {
        static_cast<Iterator*>(self)->_index = 0;
    }
};

template<typename T>
constexpr IteratorClassInfo<T>::IteratorClassInfo() {
    typeId = dart2cpp_type_id("Iterator");
    typeName = "Iterator";
    destroy = &_gcDestroy<Iterator<T>>;
    gcMark = &Iterator<T>::_gcMark_impl;
    toString = &Iterator<T>::_vptr_toString;
    get_runtimeType = &Iterator<T>::_vptr_runtimeType;
    moveNext = &Iterator<T>::_vptr_moveNext;
    current = &Iterator<T>::_vptr_current;
    reset = &Iterator<T>::_vptr_reset;
}

template<typename T>
inline constexpr IteratorClassInfo<T> Iterator<T>::_classInfo{};

// Free function wrappers for Iterator — dispatch through ClassInfo
inline bool iterator_moveNext(AnyGC* self) {
    auto* ci = static_cast<const IteratorClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->moveNext ? ci->moveNext(self) : false;
}
inline AnyGC* iterator_current(AnyGC* self) {
    auto* ci = static_cast<const IteratorClassInfo<AnyGC*>*>(self->_classInfo);
    return ci->current ? ci->current(self) : nullptr;
}
inline void iterator_reset(AnyGC* self) {
    auto* ci = static_cast<const IteratorClassInfo<AnyGC*>*>(self->_classInfo);
    if (ci->reset) ci->reset(self);
}
inline AnyGC* iterator_get(AnyGC* collection) {
    auto* ci = static_cast<const ClassInfo*>(collection->_classInfo);
    return ci && ci->get_iterator ? ci->get_iterator(collection) : nullptr;
}

// ── List<T> ──
// 对齐 Dart _collections.dart List<T>

template<typename T>
struct List : AnyGC {
    Array<T>* _data;
    static const ListClassInfo<T> _classInfo;

    List() : _data(GC::allocateLocal(new Array<T>())) { AnyGC::_classInfo = &List::_classInfo; }

    List(std::initializer_list<T> init)
        : _data(GC::allocateLocal(new Array<T>(init))) { AnyGC::_classInfo = &List::_classInfo; }

    static List* of(std::initializer_list<T> elements) {
        return GC::allocateLocal(new List(elements));
    }

    static List* empty() {
        return GC::allocateLocal(new List());
    }

    /// 对齐 Dart: List.filled(length, fill)
    static List* filled(int length, T fill) {
        auto* result = GC::allocateLocal(new List());
        for (int i = 0; i < length; i++) result->_data->_storage.push_back(fill);
        return result;
    }

    /// 对齐 Dart: List.generate(length, generator)
    static List* generate(int length, std::function<T(int)> generator) {
        auto* result = GC::allocateLocal(new List());
        for (int i = 0; i < length; i++) result->_data->_storage.push_back(generator(i));
        return result;
    }

    /// 对齐 Dart: List.generate(length, generator) — TypeFunction 版本
    static List* generate(int length, TypeFunction1<T, int64_t>* generator) {
        auto* result = GC::allocateLocal(new List());
        if (generator) {
            for (int i = 0; i < length; i++) result->_data->_storage.push_back(_unboxElem<T>(generator->fnPtr(generator, _box(static_cast<int64_t>(i)))));
        }
        return result;
    }

    /// 对齐 Dart: List.from(elements)
    static List* from(List<T>* source) {
        auto* result = GC::allocateLocal(new List());
        if (source) {
            for (int i = 0; i < source->_data->_storage.size(); i++) result->_data->_storage.push_back(source->_data->_storage[i]);
        }
        return result;
    }

    // ── ClassInfo vptr support ──
    static AnyGC* _vptr_runtimeType(AnyGC*) {
        return _box(string("List"));
    }
    static int64_t _vptr_length(AnyGC* self) {
        return static_cast<int64_t>(static_cast<List*>(self)->_data->_storage.size());
    }
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        string result = "[";
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (i > 0) result += ", ";
            result += dart_str(list->_data->_storage[i]);
        }
        result += "]";
        return _box(result);
    }
    static bool _vptr_eq(AnyGC* self, AnyGC* other) {
        return self == other;
    }
    static int64_t _vptr_hashCode(AnyGC* self) {
        return static_cast<int64_t>(reinterpret_cast<intptr_t>(self));
    }
    static bool _vptr_contains(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            return array_contains(static_cast<List*>(self)->_data, _unboxElem<T>(element));
        } else {
            return false;
        }
    }
    static AnyGC* _vptr_index(AnyGC* self, AnyGC* idx) {
        auto* list = static_cast<List*>(self);
        int64_t i = dynAs<int64_t>(idx);
        return _boxElem<T>(list->_data->_storage[static_cast<int>(i)]);
    }
    static void _vptr_setIndex(AnyGC* self, AnyGC* idx, AnyGC* val) {
        auto* list = static_cast<List*>(self);
        int64_t i = dynAs<int64_t>(idx);
        list->_data->_storage[static_cast<int>(i)] = _unboxElem<T>(val);
    }
    // List-specific getters
    static bool _vptr_isEmpty(AnyGC* self) {
        return static_cast<List*>(self)->_data->_storage.size() == 0;
    }
    static bool _vptr_isNotEmpty(AnyGC* self) {
        return static_cast<List*>(self)->_data->_storage.size() > 0;
    }
    static AnyGC* _vptr_first(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        if (list->_data->_storage.size() == 0) throw DartStateError("No element");
        return _boxElem<T>(list->_data->_storage[0]);
    }
    static AnyGC* _vptr_last(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        if (list->_data->_storage.size() == 0) throw DartStateError("No element");
        return _boxElem<T>(list->_data->_storage[list->_data->_storage.size() - 1]);
    }
    static AnyGC* _vptr_single(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        if (list->_data->_storage.size() != 1) throw DartStateError("Not single element");
        return _boxElem<T>(list->_data->_storage[0]);
    }
    static AnyGC* _vptr_reversed(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        auto* result = new List<T>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = list->_data->_storage.size() - 1; i >= 0; i--) result->_data->_storage.push_back(list->_data->_storage[i]);
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_iterator(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        return static_cast<AnyGC*>(GC::allocateLocal(new Iterator<T>(list->_data)));
    }
    // List-specific methods
    static void _vptr_add(AnyGC* self, AnyGC* arg) {
        static_cast<List*>(self)->_data->_storage.push_back(_unboxElem<T>(arg));
    }
    static void _vptr_addAll(AnyGC* self, AnyGC* arg) {
        auto* list = static_cast<List*>(self);
        auto* other = static_cast<List*>(arg);
        if (!other) return;
        for (int i = 0; i < other->_data->_storage.size(); i++) list->_data->_storage.push_back(other->_data->_storage[i]);
    }
    static void _vptr_insert(AnyGC* self, AnyGC* idx, AnyGC* val) {
        array_insert(static_cast<List*>(self)->_data, static_cast<int>(dynAs<int64_t>(idx)), _unboxElem<T>(val));
    }
    static void _vptr_insertAll(AnyGC* self, AnyGC* idx, AnyGC* other) {
        auto* list = static_cast<List*>(self);
        auto* o = static_cast<List*>(other);
        if (!o) return;
        int i = static_cast<int>(dynAs<int64_t>(idx));
        for (int j = 0; j < o->_data->_storage.size(); j++) {
            array_insert(list->_data, i, o->_data->_storage[j]);
            i++;
        }
    }
    static AnyGC* _vptr_removeAt(AnyGC* self, AnyGC* idx) {
        return _boxElem<T>(array_removeAt(static_cast<List*>(self)->_data, static_cast<int>(dynAs<int64_t>(idx))));
    }
    static bool _vptr_remove(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* list = static_cast<List*>(self);
            int idx = array_indexOf(list->_data, _unboxElem<T>(element));
            if (idx == -1) return false;
            array_removeAt(list->_data, idx);
            return true;
        } else {
            return false;
        }
    }
    static AnyGC* _vptr_removeLast(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        int len = list->_data->_storage.size();
        if (len == 0) throw DartRangeError("Cannot removeLast on empty list");
        return _boxElem<T>(array_removeAt(list->_data, len - 1));
    }
    static void _vptr_removeWhere(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = list->_data->_storage.size() - 1; i >= 0; i--) {
            if (_predApply(tf, list->_data->_storage[i])) array_removeAt(list->_data, i);
        }
    }
    static void _vptr_retainWhere(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = list->_data->_storage.size() - 1; i >= 0; i--) {
            if (!_predApply(tf, list->_data->_storage[i])) array_removeAt(list->_data, i);
        }
    }
    static void _vptr_removeRange(AnyGC* self, AnyGC* start, AnyGC* end) {
        auto* list = static_cast<List*>(self);
        int s = static_cast<int>(dynAs<int64_t>(start));
        int e = static_cast<int>(dynAs<int64_t>(end));
        int len = static_cast<int>(list->_data->_storage.size());
        if (s < 0 || e > len || s > e) throw DartRangeError("Invalid range in removeRange");
        list->_data->_storage.erase(list->_data->_storage.begin() + s, list->_data->_storage.begin() + e);
    }
    static void _vptr_fillRange(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* fill) {
        auto* list = static_cast<List*>(self);
        int s = static_cast<int>(dynAs<int64_t>(start));
        int e = static_cast<int>(dynAs<int64_t>(end));
        int len = static_cast<int>(list->_data->_storage.size());
        if (s < 0 || e > len || s > e) throw DartRangeError("Invalid range in fillRange");
        T value = fill ? _unboxElem<T>(fill) : T{};
        std::fill(list->_data->_storage.begin() + s, list->_data->_storage.begin() + e, value);
    }
    static void _vptr_clear(AnyGC* self) {
        static_cast<List*>(self)->_data->_storage.clear();
    }
    static void _vptr_sort(AnyGC* self, AnyGC* compare) {
        auto* list = static_cast<List*>(self);
        if (!compare) {
            if constexpr (_isLessThanComparable<T>::value) {
                if (list->_data->_storage.size() <= 1) return;
                std::sort(list->_data->_storage.begin(), list->_data->_storage.end());
            }
            return;
        }
        auto* cmp = static_cast<TypeFunction2<int64_t, T, T>*>(compare);
        if (list->_data->_storage.size() <= 1) return;
        std::sort(list->_data->_storage.begin(), list->_data->_storage.end(),
            [cmp](const T& a, const T& b) {
                return dynAs<int64_t>(cmp->fnPtr(cmp, _boxElem<T>(a), _boxElem<T>(b))) < 0;
            });
    }
    static int64_t _vptr_indexOf(AnyGC* self, AnyGC* element, AnyGC* start) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* list = static_cast<List*>(self);
            int64_t s = start ? dynAs<int64_t>(start) : 0;
            for (int i = static_cast<int>(s); i < list->_data->_storage.size(); i++) {
                if (list->_data->_storage[i] == _unboxElem<T>(element)) return static_cast<int64_t>(i);
            }
            return static_cast<int64_t>(-1);
        } else {
            return static_cast<int64_t>(-1);
        }
    }
    static int64_t _vptr_lastIndexOf(AnyGC* self, AnyGC* element, AnyGC* end) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* list = static_cast<List*>(self);
            int64_t e = end ? dynAs<int64_t>(end) : -1;
            int endIdx = (e == -1) ? list->_data->_storage.size() - 1 : static_cast<int>(e);
            for (int i = endIdx; i >= 0; i--) {
                if (list->_data->_storage[i] == _unboxElem<T>(element)) return static_cast<int64_t>(i);
            }
            return static_cast<int64_t>(-1);
        } else {
            return static_cast<int64_t>(-1);
        }
    }
    static int64_t _vptr_indexWhere(AnyGC* self, AnyGC* test, AnyGC* start) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        int64_t s = start ? dynAs<int64_t>(start) : 0;
        for (int i = static_cast<int>(s); i < list->_data->_storage.size(); i++) {
            if (_predApply(tf, list->_data->_storage[i])) return static_cast<int64_t>(i);
        }
        return static_cast<int64_t>(-1);
    }
    static int64_t _vptr_lastIndexWhere(AnyGC* self, AnyGC* test, AnyGC* start) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        int startIdx = start ? static_cast<int>(dynAs<int64_t>(start)) : static_cast<int>(list->_data->_storage.size()) - 1;
        if (startIdx >= static_cast<int>(list->_data->_storage.size())) startIdx = static_cast<int>(list->_data->_storage.size()) - 1;
        for (int i = startIdx; i >= 0; i--) {
            if (_predApply(tf, list->_data->_storage[i])) return static_cast<int64_t>(i);
        }
        return static_cast<int64_t>(-1);
    }
    static void _vptr_forEach(AnyGC* self, AnyGC* func) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<void, T>*>(func);
        for (int i = 0; i < list->_data->_storage.size(); i++) tf->fnPtr(tf, _boxElem<T>(list->_data->_storage[i]));
    }
    static AnyGC* _vptr_where(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        auto* result = new List<T>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (_predApply(tf, list->_data->_storage[i])) result->_data->_storage.push_back(list->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static bool _vptr_any_(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (_predApply(tf, list->_data->_storage[i])) return true;
        }
        return false;
    }
    static bool _vptr_every_(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (!_predApply(tf, list->_data->_storage[i])) return false;
        }
        return true;
    }
    static AnyGC* _vptr_firstWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (_predApply(tf, list->_data->_storage[i])) return _boxElem<T>(list->_data->_storage[i]);
        }
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_lastWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = list->_data->_storage.size() - 1; i >= 0; i--) {
            if (_predApply(tf, list->_data->_storage[i])) return _boxElem<T>(list->_data->_storage[i]);
        }
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_singleWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        bool foundMultiple = false;
        T found{};
        bool hasFound = false;
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (_predApply(tf, list->_data->_storage[i])) {
                if (hasFound) { foundMultiple = true; break; }
                found = list->_data->_storage[i];
                hasFound = true;
            }
        }
        if (foundMultiple) throw DartStateError("Too many elements");
        if (hasFound) return _boxElem<T>(found);
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_reduce(AnyGC* self, AnyGC* combine) {
        auto* list = static_cast<List*>(self);
        if (list->_data->_storage.size() == 0) throw DartStateError("No element");
        auto* cmp = static_cast<TypeFunction2<T, T, T>*>(combine);
        T value = list->_data->_storage[0];
        for (int i = 1; i < list->_data->_storage.size(); i++) value = _unboxElem<T>(cmp->fnPtr(cmp, _boxElem<T>(value), _boxElem<T>(list->_data->_storage[i])));
        return _boxElem<T>(value);
    }
    static AnyGC* _vptr_take(AnyGC* self, AnyGC* count) {
        auto* list = static_cast<List*>(self);
        int c = static_cast<int>(dynAs<int64_t>(count));
        auto* result = new List<T>();
        int end = c < list->_data->_storage.size() ? c : list->_data->_storage.size();
        result->_data->_storage.reserve(end);
        for (int i = 0; i < end; i++) result->_data->_storage.push_back(list->_data->_storage[i]);
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_skip(AnyGC* self, AnyGC* count) {
        auto* list = static_cast<List*>(self);
        int c = static_cast<int>(dynAs<int64_t>(count));
        auto* result = new List<T>();
        result->_data->_storage.reserve(list->_data->_storage.size() - c);
        for (int i = c; i < list->_data->_storage.size(); i++) result->_data->_storage.push_back(list->_data->_storage[i]);
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_takeWhile(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        auto* result = new List<T>();
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (!_predApply(tf, list->_data->_storage[i])) break;
            result->_data->_storage.push_back(list->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_skipWhile(AnyGC* self, AnyGC* test) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        auto* result = new List<T>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        bool skipping = true;
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (skipping && _predApply(tf, list->_data->_storage[i])) continue;
            skipping = false;
            result->_data->_storage.push_back(list->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_sublist(AnyGC* self, AnyGC* start, AnyGC* end) {
        auto* list = static_cast<List*>(self);
        int64_t s = dynAs<int64_t>(start);
        int actualEnd = end ? static_cast<int>(dynAs<int64_t>(end)) : list->_data->_storage.size();
        auto* result = new List<T>();
        result->_data->_storage.reserve(actualEnd - static_cast<int>(s));
        for (int i = static_cast<int>(s); i < actualEnd; i++) result->_data->_storage.push_back(list->_data->_storage[i]);
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_getRange(AnyGC* self, AnyGC* start, AnyGC* end) {
        return _vptr_sublist(self, start, end);
    }
    static AnyGC* _vptr_join(AnyGC* self, AnyGC* separator) {
        auto* list = static_cast<List*>(self);
        string result;
        string sep = separator ? dynAs<string>(separator) : "";
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if (i > 0) result += sep;
            result += dart_str(list->_data->_storage[i]);
        }
        return _box(result);
    }
    static AnyGC* _vptr_toList(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        auto* result = GC::allocateLocal(new List<T>());
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) result->_data->_storage.push_back(list->_data->_storage[i]);
        return static_cast<AnyGC*>(result);
    }
    static AnyGC* _vptr_toSet(AnyGC* self);   // 定义在 Set 之后
    static AnyGC* _vptr_followedBy(AnyGC* self, AnyGC* other) {
        auto* list = static_cast<List*>(self);
        auto* o = static_cast<List*>(other);
        auto* result = new List<T>();
        int total = list->_data->_storage.size() + (o ? o->_data->_storage.size() : 0);
        result->_data->_storage.reserve(total);
        for (int i = 0; i < list->_data->_storage.size(); i++) result->_data->_storage.push_back(list->_data->_storage[i]);
        if (o) {
            for (int i = 0; i < o->_data->_storage.size(); i++) result->_data->_storage.push_back(o->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_asMap(AnyGC* self);   // 定义在 Map 之后
    static AnyGC* _vptr_plus(AnyGC* self, AnyGC* other) {
        return _vptr_followedBy(self, other);
    }
    static AnyGC* _vptr_elementAt(AnyGC* self, AnyGC* index) {
        auto* list = static_cast<List*>(self);
        return _boxElem<T>(list->_data->_storage[static_cast<int>(dynAs<int64_t>(index))]);
    }
    // Template method dispatch (result emitted as AnyGC*)
    static AnyGC* _vptr_map(AnyGC* self, AnyGC* func) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<AnyGC*, T>*>(func);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            result->_data->_storage.push_back(dynAs<AnyGC*>(tf->fnPtr(tf, _boxElem(list->_data->_storage[i]))));
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_expand(AnyGC* self, AnyGC* func) {
        auto* list = static_cast<List*>(self);
        auto* tf = static_cast<TypeFunction1<AnyGC*, T>*>(func);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            AnyGC* inner = tf->fnPtr(tf, _boxElem(list->_data->_storage[i]));
            if (!inner) continue;
            AnyGC* it = iterator_get(inner);
            while (it && iterator_moveNext(it)) {
                result->_data->_storage.push_back(iterator_current(it));
            }
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_cast_(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            result->_data->_storage.push_back(_boxElem<T>(list->_data->_storage[i]));
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_fold(AnyGC* self, AnyGC* initial, AnyGC* combine) {
        auto* list = static_cast<List*>(self);
        auto* cmp = static_cast<TypeFunction2<AnyGC*, AnyGC*, T>*>(combine);
        AnyGC* value = initial;
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            value = cmp->fnPtr(cmp, value, _boxElem(list->_data->_storage[i]));
        }
        return value;
    }
    static AnyGC* _vptr_whereType(AnyGC* self) {
        auto* list = static_cast<List*>(self);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            if constexpr (std::is_pointer_v<T>) {
                result->_data->_storage.push_back(static_cast<AnyGC*>(list->_data->_storage[i]));
            }
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }

    // ── GC ──

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* list = static_cast<List*>(self);
        if (list->_data) _gcEdge(list->_data, flag);
    }
};

template<typename T>
constexpr ListClassInfo<T>::ListClassInfo() {
    typeId = dart2cpp_type_id("List");
    typeName = "List";
    destroy = &_gcDestroy<List<T>>;
    // Base ClassInfo fields
    toString = &List<T>::_vptr_toString;
    get_runtimeType = &List<T>::_vptr_runtimeType;
    get_length = &List<T>::_vptr_length;
    eq = &List<T>::_vptr_eq;
    get_hashCode = &List<T>::_vptr_hashCode;
    contains = &List<T>::_vptr_contains;
    index = &List<T>::_vptr_index;
    setIndex = &List<T>::_vptr_setIndex;
    gcMark = &List<T>::_gcMark_impl;
    // List-specific getters
    get_isEmpty = &List<T>::_vptr_isEmpty;
    get_isNotEmpty = &List<T>::_vptr_isNotEmpty;
    get_first = &List<T>::_vptr_first;
    get_last = &List<T>::_vptr_last;
    get_single = &List<T>::_vptr_single;
    get_reversed = &List<T>::_vptr_reversed;
    get_iterator = &List<T>::_vptr_iterator;
    // List-specific methods
    add = &List<T>::_vptr_add;
    addAll = &List<T>::_vptr_addAll;
    insert = &List<T>::_vptr_insert;
    insertAll = &List<T>::_vptr_insertAll;
    removeAt = &List<T>::_vptr_removeAt;
    remove = &List<T>::_vptr_remove;
    removeLast = &List<T>::_vptr_removeLast;
    removeWhere = &List<T>::_vptr_removeWhere;
    retainWhere = &List<T>::_vptr_retainWhere;
    removeRange = &List<T>::_vptr_removeRange;
    fillRange = &List<T>::_vptr_fillRange;
    clear = &List<T>::_vptr_clear;
    sort = &List<T>::_vptr_sort;
    indexOf = &List<T>::_vptr_indexOf;
    lastIndexOf = &List<T>::_vptr_lastIndexOf;
    indexWhere = &List<T>::_vptr_indexWhere;
    lastIndexWhere = &List<T>::_vptr_lastIndexWhere;
    forEach = &List<T>::_vptr_forEach;
    where = &List<T>::_vptr_where;
    any_ = &List<T>::_vptr_any_;
    every_ = &List<T>::_vptr_every_;
    firstWhere = &List<T>::_vptr_firstWhere;
    lastWhere = &List<T>::_vptr_lastWhere;
    singleWhere = &List<T>::_vptr_singleWhere;
    reduce = &List<T>::_vptr_reduce;
    take = &List<T>::_vptr_take;
    skip = &List<T>::_vptr_skip;
    takeWhile = &List<T>::_vptr_takeWhile;
    skipWhile = &List<T>::_vptr_skipWhile;
    sublist = &List<T>::_vptr_sublist;
    getRange = &List<T>::_vptr_getRange;
    join = &List<T>::_vptr_join;
    toList = &List<T>::_vptr_toList;
    toSet = &List<T>::_vptr_toSet;
    followedBy = &List<T>::_vptr_followedBy;
    asMap = &List<T>::_vptr_asMap;
    plus = &List<T>::_vptr_plus;
    elementAt = &List<T>::_vptr_elementAt;
    map = &List<T>::_vptr_map;
    expand = &List<T>::_vptr_expand;
    cast_ = &List<T>::_vptr_cast_;
    fold = &List<T>::_vptr_fold;
    whereType = &List<T>::_vptr_whereType;
}

template<typename T>
inline constexpr ListClassInfo<T> List<T>::_classInfo{};

// ── Array<T>::Array(List<T>*) 实现（需要 List 完整定义） ──

template<typename T>
Array<T>::Array(List<T>* list) {
    AnyGC::_classInfo = &_classInfo;
    if (list) {
        _storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            _storage.push_back(list->_data->_storage[i]);
        }
    }
}

// ── MapEntry<K,V> ──

// ── MapEntry<K,V> — AnyGC 子类（指针语义），方法抽象进 ClassInfo ──

template<typename K, typename V>
struct MapEntryClassInfo;

template<typename K, typename V>
struct MapEntry : AnyGC {
    K key;
    V value;
    static const MapEntryClassInfo<K, V> _classInfo;

    MapEntry() : key(), value() { AnyGC::_classInfo = &_classInfo; }
    MapEntry(K k, V v) : key(std::move(k)), value(std::move(v)) { AnyGC::_classInfo = &_classInfo; }

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* e = static_cast<MapEntry*>(self);
        return _box(_anyToString(_boxElem<K>(e->key)) + string(": ") + _anyToString(_boxElem<V>(e->value)));
    }
    static AnyGC* _vptr_runtimeType(AnyGC*) { return _box(string("MapEntry")); }
    static bool _vptr_eq(AnyGC* self, AnyGC* other) {
        auto* a = static_cast<MapEntry*>(self);
        auto* b = static_cast<MapEntry*>(other);
        // 指针成员按身份比较（对齐 Dart Object.== 默认语义），值成员按值比较
        return a->key == b->key && a->value == b->value;
    }
    static int64_t _vptr_hashCode(AnyGC* self) {
        // 身份哈希（对齐 Dart 默认 hashCode）
        return static_cast<int64_t>(reinterpret_cast<uintptr_t>(self) >> 4);
    }
    static AnyGC* _vptr_get_key(AnyGC* self) { return _boxElem<K>(static_cast<MapEntry*>(self)->key); }
    static AnyGC* _vptr_get_value(AnyGC* self) { return _boxElem<V>(static_cast<MapEntry*>(self)->value); }
    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* e = static_cast<MapEntry*>(self);
        if constexpr (std::is_pointer_v<K>) {
            if constexpr (std::is_base_of_v<AnyGC, std::remove_pointer_t<K>>) { if (e->key) _gcEdge(e->key, flag); }
        }
        if constexpr (std::is_pointer_v<V>) {
            if constexpr (std::is_base_of_v<AnyGC, std::remove_pointer_t<V>>) { if (e->value) _gcEdge(e->value, flag); }
        }
    }
};

template<typename K, typename V>
struct MapEntryClassInfo : ClassInfo {
    constexpr MapEntryClassInfo() {
        typeId = dart2cpp_type_id("MapEntry");
        typeName = "MapEntry";
        destroy = &_gcDestroy<MapEntry<K, V>>;
        gcMark = &MapEntry<K, V>::_gcMark_impl;
        toString = &MapEntry<K, V>::_vptr_toString;
        get_runtimeType = &MapEntry<K, V>::_vptr_runtimeType;
        eq = &MapEntry<K, V>::_vptr_eq;
        get_hashCode = &MapEntry<K, V>::_vptr_hashCode;
        get_key = &MapEntry<K, V>::_vptr_get_key;
        get_value = &MapEntry<K, V>::_vptr_get_value;
    }
};

template<typename K, typename V>
inline constexpr MapEntryClassInfo<K, V> MapEntry<K, V>::_classInfo{};

// ── Map<K,V> ──
// 对齐 Dart _collections.dart Map<K,V>

template<typename K>
inline size_t _mapKeyHash(const K& key) {
    if constexpr (std::is_pointer_v<K>) {
        return static_cast<size_t>(reinterpret_cast<uintptr_t>(key) >> 4);
    } else if constexpr (std::is_integral_v<K> || std::is_enum_v<K>) {
        return static_cast<size_t>(static_cast<uint64_t>(key)) * static_cast<size_t>(11400714819323198485ull);
    } else if constexpr (std::is_same_v<K, string>) {
        return key.hashValue();
    } else if constexpr (std::is_floating_point_v<K>) {
        static_assert(sizeof(K) <= sizeof(size_t), "float key wider than size_t");
        size_t h = 0;
        std::memcpy(&h, &key, sizeof(K));
        return h;
    } else {
        // 没有专用哈希的键全部落在同一条探测链上，比较仍走 ==。
        return 0;
    }
}

template<typename K, typename V>
struct Map : AnyGC {
    Array<K>* _keys;
    Array<V>* _values;
    /// 开放寻址：槽值是 _keys 下标，-1 为空。随对象 memcpy；仅析构释放。
    int32_t* _slots = nullptr;
    int _slotCap = 0;
    int _hashGen = 0;
    int _builtGen = -1;
    static const MapClassInfo<K, V> _classInfo;

    ~Map() {
        if (_slots) ::operator delete(_slots);
    }

    Map()
        : _keys(GC::allocateLocal(new Array<K>())),
          _values(GC::allocateLocal(new Array<V>())) { AnyGC::_classInfo = &Map::_classInfo; }

    static Map* empty() {
        return GC::allocateLocal(new Map());
    }

    /// 对齐 Dart: Map.of(source) — 从已有 map 复制
    static Map* of(Map<K, V>* source) {
        auto* result = GC::allocateLocal(new Map());
        if (source) {
            int n = source->_keys->_storage.size();
            result->_keys->_storage.reserve(n);
            result->_values->_storage.reserve(n);
            for (int i = 0; i < n; i++) {
                result->_keys->_storage.push_back(source->_keys->_storage[i]);
                result->_values->_storage.push_back(source->_values->_storage[i]);
            }
        }
        return result;
    }

    /// 对齐 Dart: Map.from(source) — 从已有 map 复制（允许类型转换）
    static Map* from(Map<K, V>* source) {
        return of(source);
    }

    /// Map.from with different source value type (e.g., AnyGC* → int64_t)
    template<typename SK, typename SV>
    static Map* from(Map<SK, SV>* source) {
        auto* result = GC::allocateLocal(new Map());
        if (source) {
            int n = source->_keys->_storage.size();
            result->_keys->_storage.reserve(n);
            result->_values->_storage.reserve(n);
            for (int i = 0; i < n; i++) {
                auto& k = source->_keys->_storage[i];
                auto& v = source->_values->_storage[i];
                // Convert key
                K ck;
                if constexpr (std::is_same_v<K, SK>) { ck = k; }
                else if constexpr (std::is_pointer_v<K> && std::is_pointer_v<SK>) { ck = static_cast<K>(k); }
                else if constexpr (std::is_same_v<K, string> && std::is_pointer_v<SK>) { ck = dynAs<string>(k); }
                else { ck = static_cast<K>(k); }
                // Convert value
                V cv;
                if constexpr (std::is_same_v<V, SV>) { cv = v; }
                else if constexpr (std::is_pointer_v<V> && std::is_pointer_v<SV>) { cv = static_cast<V>(v); }
                else if constexpr (std::is_same_v<V, int64_t> && std::is_pointer_v<SV>) { cv = dynAs<int64_t>(v); }
                else if constexpr (std::is_same_v<V, double> && std::is_pointer_v<SV>) { cv = dynAs<double>(v); }
                else if constexpr (std::is_same_v<V, bool> && std::is_pointer_v<SV>) { cv = dynAs<bool>(v); }
                else if constexpr (std::is_same_v<V, string> && std::is_pointer_v<SV>) { cv = dynAs<string>(v); }
                else if constexpr (std::is_pointer_v<V> && std::is_same_v<SV, int64_t>) { cv = static_cast<V>(GC::allocateLocal(new IntBox(v))); }
                else { cv = static_cast<V>(v); }
                result->_keys->_storage.push_back(ck);
                result->_values->_storage.push_back(cv);
            }
        }
        return result;
    }

    /// 对齐 Dart: Map.fromEntries(entries)
    static Map* fromEntries(List<MapEntry<K, V>*>* entries) {
        auto* result = GC::allocateLocal(new Map());
        if (entries) {
            int n = entries->_data->_storage.size();
            result->_keys->_storage.reserve(n);
            result->_values->_storage.reserve(n);
            for (int i = 0; i < n; i++) {
                auto* e = entries->_data->_storage[i];
                if (!e) continue;
                result->_keys->_storage.push_back(e->key);
                result->_values->_storage.push_back(e->value);
            }
        }
        return result;
    }

    /// 对齐 Dart: Map.unmodifiable(source) — 语义上等同 of（C++ 不强制不可变）
    static Map* unmodifiable(Map<K, V>* source) {
        return of(source);
    }

    /// 对齐 Dart: Map.fromIterables(keys, values)
    static Map* fromIterables(List<K>* keys, List<V>* values) {
        auto* result = GC::allocateLocal(new Map());
        if (keys && values) {
            int len = std::min(keys->_data->_storage.size(), values->_data->_storage.size());
            result->_keys->_storage.reserve(len);
            result->_values->_storage.reserve(len);
            for (int i = 0; i < len; i++) {
                result->_keys->_storage.push_back(keys->_data->_storage[i]);
                result->_values->_storage.push_back(values->_data->_storage[i]);
            }
        }
        return result;
    }

    // ── ClassInfo dispatch support ──
    void rebuildIndex() {
        int n = _keys->_storage.size();
        int cap = 8;
        int need = n < 1 ? 8 : n * 2;
        while (cap < need && cap < 0x40000000) cap <<= 1;
        if (_slotCap != cap) {
            if (_slots) ::operator delete(_slots);
            _slots = static_cast<int32_t*>(::operator new(sizeof(int32_t) * static_cast<size_t>(cap)));
            _slotCap = cap;
        }
        for (int i = 0; i < _slotCap; i++) _slots[i] = -1;
        for (int i = 0; i < n; i++) placeSlot(i);
        _builtGen = _hashGen;
    }

    void placeSlot(int index) {
        const K& key = _keys->_storage[index];
        uint32_t mask = static_cast<uint32_t>(_slotCap - 1);
        uint32_t h = static_cast<uint32_t>(_mapKeyHash(key)) & mask;
        while (_slots[h] >= 0) {
            // 批量构造可能写入重复键；保留较小下标，与线性查找的“先出现者优先”一致。
            if (_keys->_storage[_slots[h]] == key) return;
            h = (h + 1) & mask;
        }
        _slots[h] = index;
    }

    int find(const K& key) {
        if (_builtGen != _hashGen) rebuildIndex();
        if (_slotCap == 0) return -1;
        uint32_t mask = static_cast<uint32_t>(_slotCap - 1);
        uint32_t h = static_cast<uint32_t>(_mapKeyHash(key)) & mask;
        for (int n = 0; n < _slotCap; n++) {
            int32_t idx = _slots[h];
            if (idx < 0) return -1;
            if (_keys->_storage[idx] == key) return idx;
            h = (h + 1) & mask;
        }
        return -1;
    }

    /// 表已是最新时增量插入；否则只作废，下次 find 整表重建。
    void appendNew(const K& key, const V& val) {
        _keys->_storage.push_back(key);
        _values->_storage.push_back(val);
        if (_builtGen == _hashGen && _slotCap > 0) {
            if (_keys->_storage.size() * 2 > _slotCap) {
                _hashGen++;
                rebuildIndex();
            } else {
                placeSlot(_keys->_storage.size() - 1);
            }
        } else {
            _hashGen++;
        }
    }

    void eraseAt(int idx) {
        array_removeAt(_keys, idx);
        array_removeAt(_values, idx);
        _hashGen++;
    }

    void set(K key, V val) {
        int idx = find(key);
        if (idx != -1) {
            _values->_storage[idx] = val;
        } else {
            appendNew(key, val);
        }
    }
    static AnyGC* _vptr_runtimeType(AnyGC*) {
        return _box(string("Map"));
    }
    static int64_t _vptr_length(AnyGC* self) {
        return static_cast<int64_t>(static_cast<Map*>(self)->_keys->_storage.size());
    }
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        if (map->_keys->_storage.size() == 0) return _box(string("{}"));
        string result = "{";
        for (int i = 0; i < map->_keys->_storage.size(); i++) {
            if (i > 0) result += ", ";
            result += dart_str(map->_keys->_storage[i]) + ": " + dart_str(map->_values->_storage[i]);
        }
        result += "}";
        return _box(result);
    }
    static bool _vptr_eq(AnyGC* self, AnyGC* other) {
        return self == other;
    }
    static int64_t _vptr_hashCode(AnyGC* self) {
        return static_cast<int64_t>(reinterpret_cast<intptr_t>(self));
    }
    static AnyGC* _vptr_index(AnyGC* self, AnyGC* key) {
        auto* map = static_cast<Map*>(self);
        K k = _unboxElem<K>(key);
        int idx = map->find(k);
        if (idx == -1) return nullptr;
        return _boxElem<V>(map->_values->_storage[idx]);
    }
    static void _vptr_setIndex(AnyGC* self, AnyGC* key, AnyGC* val) {
        static_cast<Map*>(self)->set(_unboxElem<K>(key), _unboxElem<V>(val));
    }
    static bool _vptr_containsKey(AnyGC* self, AnyGC* key) {
        return static_cast<Map*>(self)->find(_unboxElem<K>(key)) != -1;
    }
    // Map-specific getters
    static bool _vptr_isEmpty(AnyGC* self) {
        return static_cast<Map*>(self)->_keys->_storage.size() == 0;
    }
    static bool _vptr_isNotEmpty(AnyGC* self) {
        return static_cast<Map*>(self)->_keys->_storage.size() > 0;
    }
    static AnyGC* _vptr_keys(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        auto* result = GC::allocateLocal(new List<K>());
        result->_data->_storage.reserve(map->_keys->_storage.size());
        for (int i = 0; i < map->_keys->_storage.size(); i++) result->_data->_storage.push_back(map->_keys->_storage[i]);
        return static_cast<AnyGC*>(result);
    }
    static AnyGC* _vptr_values(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        auto* result = GC::allocateLocal(new List<V>());
        result->_data->_storage.reserve(map->_values->_storage.size());
        for (int i = 0; i < map->_values->_storage.size(); i++) result->_data->_storage.push_back(map->_values->_storage[i]);
        return static_cast<AnyGC*>(result);
    }
    static AnyGC* _vptr_entries(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        auto* result = new List<MapEntry<K, V>*>();
        result->_data->_storage.reserve(map->_keys->_storage.size());
        for (int i = 0; i < map->_keys->_storage.size(); i++) {
            result->_data->_storage.push_back(GC::allocateLocal(new MapEntry<K, V>(map->_keys->_storage[i], map->_values->_storage[i])));
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    // Map-specific methods
    static AnyGC* _vptr_remove(AnyGC* self, AnyGC* key) {
        auto* map = static_cast<Map*>(self);
        K k = _unboxElem<K>(key);
        int idx = map->find(k);
        if (idx == -1) return _boxElem<V>(V());
        V removed = map->_values->_storage[idx];
        map->eraseAt(idx);
        return _boxElem<V>(removed);
    }
    static bool _vptr_containsValue(AnyGC* self, AnyGC* val) {
        if constexpr (_isEqualityComparable<V>::value) {
            return array_indexOf(static_cast<Map*>(self)->_values, _unboxElem<V>(val)) != -1;
        } else {
            return false;
        }
    }
    static void _vptr_forEach(AnyGC* self, AnyGC* action) {
        auto* map = static_cast<Map*>(self);
        auto* tf = static_cast<TypeFunction2<void, K, V>*>(action);
        for (int i = 0; i < map->_keys->_storage.size(); i++) tf->fnPtr(tf, _boxElem<K>(map->_keys->_storage[i]), _boxElem<V>(map->_values->_storage[i]));
    }
    static void _vptr_clear(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        map->_keys->_storage.clear();
        map->_values->_storage.clear();
        map->_hashGen++;
    }
    static AnyGC* _vptr_putIfAbsent(AnyGC* self, AnyGC* key, AnyGC* ifAbsent) {
        auto* map = static_cast<Map*>(self);
        K k = _unboxElem<K>(key);
        int idx = map->find(k);
        if (idx != -1) return _boxElem<V>(map->_values->_storage[idx]);
        AnyGC* boxed = static_cast<TypeFunction0<V>*>(ifAbsent)->fnPtr(ifAbsent);
        map->appendNew(k, _unboxElem<V>(boxed));
        return boxed;
    }
    static AnyGC* _vptr_update(AnyGC* self, AnyGC* key, AnyGC* updateFn, AnyGC* ifAbsent) {
        auto* map = static_cast<Map*>(self);
        K k = _unboxElem<K>(key);
        int idx = map->find(k);
        if (idx != -1) {
            AnyGC* boxed = static_cast<TypeFunction1<V, V>*>(updateFn)->fnPtr(updateFn, _boxElem<V>(map->_values->_storage[idx]));
            map->_values->_storage[idx] = _unboxElem<V>(boxed);
            return boxed;
        }
        if (ifAbsent) {
            AnyGC* boxed = static_cast<TypeFunction0<V>*>(ifAbsent)->fnPtr(ifAbsent);
            map->appendNew(k, _unboxElem<V>(boxed));
            return boxed;
        }
        throw DartArgumentError("Key not found");
    }
    static void _vptr_updateAll(AnyGC* self, AnyGC* updateFn) {
        auto* map = static_cast<Map*>(self);
        auto* tf = static_cast<TypeFunction2<V, K, V>*>(updateFn);
        for (int i = 0; i < map->_keys->_storage.size(); i++) {
            map->_values->_storage[i] = _unboxElem<V>(tf->fnPtr(tf, _boxElem<K>(map->_keys->_storage[i]), _boxElem<V>(map->_values->_storage[i])));
        }
    }
    static void _vptr_addAll(AnyGC* self, AnyGC* other) {
        auto* map = static_cast<Map*>(self);
        auto* o = static_cast<Map*>(other);
        if (!o) return;
        map->_keys->_storage.reserve(map->_keys->_storage.size() + o->_keys->_storage.size());
        map->_values->_storage.reserve(map->_values->_storage.size() + o->_values->_storage.size());
        for (int i = 0; i < o->_keys->_storage.size(); i++) {
            map->set(o->_keys->_storage[i], o->_values->_storage[i]);
        }
    }
    static void _vptr_addEntries(AnyGC* self, AnyGC* newEntries) {
        auto* map = static_cast<Map*>(self);
        auto* entries = static_cast<List<MapEntry<K, V>*>*>(newEntries);
        if (!entries) return;
        int n = entries->_data->_storage.size();
        map->_keys->_storage.reserve(map->_keys->_storage.size() + n);
        map->_values->_storage.reserve(map->_values->_storage.size() + n);
        for (int i = 0; i < n; i++) {
            auto* e = entries->_data->_storage[i];
            if (!e) continue;
            map->set(e->key, e->value);
        }
    }
    static void _vptr_removeWhere(AnyGC* self, AnyGC* test) {
        auto* map = static_cast<Map*>(self);
        auto* tf = static_cast<TypeFunction2<bool, K, V>*>(test);
        for (int i = map->_keys->_storage.size() - 1; i >= 0; i--) {
            if (dynAs<bool>(tf->fnPtr(tf, _boxElem<K>(map->_keys->_storage[i]), _boxElem<V>(map->_values->_storage[i])))) {
                array_removeAt(map->_keys, i);
                array_removeAt(map->_values, i);
                map->_hashGen++;
            }
        }
    }
    static AnyGC* _vptr_map(AnyGC* self, AnyGC* func) {
        auto* map = static_cast<Map*>(self);
        auto* tf = static_cast<TypeFunction2<AnyGC*, K, V>*>(func);
        auto* result = new Map<AnyGC*, AnyGC*>();
        int n = map->_keys->_storage.size();
        result->_keys->_storage.reserve(n);
        result->_values->_storage.reserve(n);
        for (int i = 0; i < n; i++) {
            AnyGC* entryObj = tf->fnPtr(tf, _boxElem(map->_keys->_storage[i]), _boxElem(map->_values->_storage[i]));
            // 经 ClassInfo get_key/get_value 派发：闭包返回的 MapEntry<K2,V2> 模板参数
            // 与目标 map 的 AnyGC* 不同，不能直接 static_cast 模板实例
            if (!entryObj || !entryObj->_classInfo || !entryObj->_classInfo->get_key) continue;
            AnyGC* ek = entryObj->_classInfo->get_key(entryObj);
            AnyGC* ev = entryObj->_classInfo->get_value(entryObj);
            int idx = array_indexOf(result->_keys, ek);
            if (idx != -1) {
                result->_values->_storage[idx] = ev;
            } else {
                result->_keys->_storage.push_back(ek);
                result->_values->_storage.push_back(ev);
            }
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_cast_(AnyGC* self) {
        auto* map = static_cast<Map*>(self);
        auto* result = new Map<AnyGC*, AnyGC*>();
        int n = map->_keys->_storage.size();
        result->_keys->_storage.reserve(n);
        result->_values->_storage.reserve(n);
        for (int i = 0; i < n; i++) {
            auto k = _boxElem<K>(map->_keys->_storage[i]);
            auto v = _boxElem<V>(map->_values->_storage[i]);
            int idx = array_indexOf(result->_keys, k);
            if (idx != -1) {
                result->_values->_storage[idx] = v;
            } else {
                result->_keys->_storage.push_back(k);
                result->_values->_storage.push_back(v);
            }
        }
        return GC::allocateLocal(result);
    }

    // ── GC ──

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* map = static_cast<Map*>(self);
        if (map->_keys) _gcEdge(map->_keys, flag);
        if (map->_values) _gcEdge(map->_values, flag);
    }
};

template<typename K, typename V>
constexpr MapClassInfo<K, V>::MapClassInfo() {
    typeId = dart2cpp_type_id("Map");
    typeName = "Map";
    destroy = &_gcDestroy<Map<K, V>>;
    // Base ClassInfo fields
    toString = &Map<K, V>::_vptr_toString;
    get_runtimeType = &Map<K, V>::_vptr_runtimeType;
    get_length = &Map<K, V>::_vptr_length;
    eq = &Map<K, V>::_vptr_eq;
    get_hashCode = &Map<K, V>::_vptr_hashCode;
    index = &Map<K, V>::_vptr_index;
    setIndex = &Map<K, V>::_vptr_setIndex;
    containsKey = &Map<K, V>::_vptr_containsKey;
    gcMark = &Map<K, V>::_gcMark_impl;
    // Map-specific fields
    get_isEmpty = &Map<K, V>::_vptr_isEmpty;
    get_isNotEmpty = &Map<K, V>::_vptr_isNotEmpty;
    get_keys = &Map<K, V>::_vptr_keys;
    get_values = &Map<K, V>::_vptr_values;
    get_entries = &Map<K, V>::_vptr_entries;
    put = &Map<K, V>::_vptr_setIndex;
    remove = &Map<K, V>::_vptr_remove;
    containsValue = &Map<K, V>::_vptr_containsValue;
    forEach = &Map<K, V>::_vptr_forEach;
    clear = &Map<K, V>::_vptr_clear;
    putIfAbsent = &Map<K, V>::_vptr_putIfAbsent;
    update = &Map<K, V>::_vptr_update;
    updateAll = &Map<K, V>::_vptr_updateAll;
    addAll = &Map<K, V>::_vptr_addAll;
    addEntries = &Map<K, V>::_vptr_addEntries;
    removeWhere = &Map<K, V>::_vptr_removeWhere;
    map = &Map<K, V>::_vptr_map;
    cast_ = &Map<K, V>::_vptr_cast_;
}

template<typename K, typename V>
inline constexpr MapClassInfo<K, V> Map<K, V>::_classInfo{};

// ── Set<T> ──
// 对齐 Dart _collections.dart Set<T>

template<typename T>
struct Set : AnyGC {
    static const SetClassInfo<T> _classInfo;
    Array<T>* _data;
    /// 开放寻址：槽值是 _data 下标，-1 为空。随对象 memcpy；仅析构释放。
    int32_t* _slots = nullptr;
    int _slotCap = 0;
    int _hashGen = 0;
    int _builtGen = -1;

    ~Set() {
        if (_slots) ::operator delete(_slots);
    }

    void rebuildIndex() {
        int n = _data->_storage.size();
        int cap = 8;
        int need = n < 1 ? 8 : n * 2;
        while (cap < need && cap < 0x40000000) cap <<= 1;
        if (_slotCap != cap) {
            if (_slots) ::operator delete(_slots);
            _slots = static_cast<int32_t*>(::operator new(sizeof(int32_t) * static_cast<size_t>(cap)));
            _slotCap = cap;
        }
        for (int i = 0; i < _slotCap; i++) _slots[i] = -1;
        for (int i = 0; i < n; i++) placeSlot(i);
        _builtGen = _hashGen;
    }

    void placeSlot(int index) {
        const T& value = _data->_storage[index];
        uint32_t mask = static_cast<uint32_t>(_slotCap - 1);
        uint32_t h = static_cast<uint32_t>(_mapKeyHash(value)) & mask;
        while (_slots[h] >= 0) {
            if (_data->_storage[_slots[h]] == value) return;
            h = (h + 1) & mask;
        }
        _slots[h] = index;
    }

    int find(const T& value) {
        if (_builtGen != _hashGen) rebuildIndex();
        if (_slotCap == 0) return -1;
        uint32_t mask = static_cast<uint32_t>(_slotCap - 1);
        uint32_t h = static_cast<uint32_t>(_mapKeyHash(value)) & mask;
        for (int n = 0; n < _slotCap; n++) {
            int32_t idx = _slots[h];
            if (idx < 0) return -1;
            if (_data->_storage[idx] == value) return idx;
            h = (h + 1) & mask;
        }
        return -1;
    }

    bool addElem(const T& value) {
        if (find(value) >= 0) return false;
        _data->_storage.push_back(value);
        if (_builtGen == _hashGen && _slotCap > 0) {
            if (_data->_storage.size() * 2 > _slotCap) {
                _hashGen++;
                rebuildIndex();
            } else {
                placeSlot(_data->_storage.size() - 1);
            }
        } else {
            _hashGen++;
        }
        return true;
    }

    bool eraseElem(const T& value) {
        int idx = find(value);
        if (idx < 0) return false;
        array_removeAt(_data, idx);
        _hashGen++;
        return true;
    }

    Set() : _data(GC::allocateLocal(new Array<T>())) { AnyGC::_classInfo = &_classInfo; }

    Set(std::initializer_list<T> init)
        : _data(GC::allocateLocal(new Array<T>())) {
        AnyGC::_classInfo = &_classInfo;
        _data->_storage.reserve(static_cast<int>(init.size()));
        for (const auto& e : init) addElem(e);
    }

    static Set* of(std::initializer_list<T> elements) {
        return GC::allocateLocal(new Set(elements));
    }

    static Set* empty() {
        return GC::allocateLocal(new Set());
    }

    /// 对齐 Dart: Set.from(iterable)
    static Set* from(List<T>* source) {
        auto* result = GC::allocateLocal(new Set());
        if (source) {
            result->_data->_storage.reserve(source->_data->_storage.size());
            for (int i = 0; i < source->_data->_storage.size(); i++) {
                result->addElem(source->_data->_storage[i]);
            }
        }
        return result;
    }

    /// 对齐 Dart: Set.unmodifiable(source) — 语义等同 from
    static Set* unmodifiable(Set<T>* source) {
        auto* result = GC::allocateLocal(new Set());
        if (source) {
            result->_data->_storage.reserve(source->_data->_storage.size());
            for (int i = 0; i < source->_data->_storage.size(); i++) {
                result->_data->_storage.push_back(source->_data->_storage[i]);
            }
        }
        return result;
    }

    // ── vptrSet support ──
    static AnyGC* _vptr_runtimeType(AnyGC*) {
        return _box(string("Set"));
    }
    static int64_t _vptr_length(AnyGC* self) {
        return static_cast<int64_t>(static_cast<Set*>(self)->_data->_storage.size());
    }
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        string result = "{";
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (i > 0) result += ", ";
            result += dart_str(set->_data->_storage[i]);
        }
        result += "}";
        return _box(result);
    }
    static bool _vptr_eq(AnyGC* self, AnyGC* other) {
        return self == other;
    }
    static int64_t _vptr_hashCode(AnyGC* self) {
        return static_cast<int64_t>(reinterpret_cast<intptr_t>(self));
    }
    static bool _vptr_contains(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            return static_cast<Set*>(self)->find(_unboxElem<T>(element)) >= 0;
        } else {
            return false;
        }
    }
    // Set-specific getters
    static bool _vptr_isEmpty(AnyGC* self) {
        return static_cast<Set*>(self)->_data->_storage.size() == 0;
    }
    static bool _vptr_isNotEmpty(AnyGC* self) {
        return static_cast<Set*>(self)->_data->_storage.size() > 0;
    }
    static AnyGC* _vptr_first(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        if (set->_data->_storage.size() == 0) throw DartStateError("No element");
        return _boxElem<T>(set->_data->_storage[0]);
    }
    static AnyGC* _vptr_last(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        if (set->_data->_storage.size() == 0) throw DartStateError("No element");
        return _boxElem<T>(set->_data->_storage[set->_data->_storage.size() - 1]);
    }
    static AnyGC* _vptr_single(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        if (set->_data->_storage.size() != 1) throw DartStateError("Not single element");
        return _boxElem<T>(set->_data->_storage[0]);
    }
    static AnyGC* _vptr_iterator(AnyGC* self) {
        return static_cast<AnyGC*>(GC::allocateLocal(new Iterator<T>(static_cast<Set*>(self)->_data)));
    }
    // Set-specific methods
    static bool _vptr_add(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            return static_cast<Set*>(self)->addElem(_unboxElem<T>(element));
        } else {
            return false;
        }
    }
    static void _vptr_addAll(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* o = static_cast<Set*>(other);
            if (!o) return;
            set->_data->_storage.reserve(set->_data->_storage.size() + o->_data->_storage.size());
            for (int i = 0; i < o->_data->_storage.size(); i++) {
                T elem = o->_data->_storage[i];
                set->addElem(elem);
            }
        }
    }
    static bool _vptr_remove(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            return static_cast<Set*>(self)->eraseElem(_unboxElem<T>(element));
        } else {
            return false;
        }
    }
    static bool _vptr_containsAll(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* o = static_cast<List<T>*>(other);
            if (!o) return false;
            for (const T& elem : o->_data->_storage) {
                if (set->find(elem) < 0) return false;
            }
            return true;
        } else {
            return false;
        }
    }
    static void _vptr_removeWhere(AnyGC* self, AnyGC* test) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = set->_data->_storage.size() - 1; i >= 0; i--) {
            if (_predApply(tf, set->_data->_storage[i])) {
                array_removeAt(set->_data, i);
                set->_hashGen++;
            }
        }
    }
    static void _vptr_retainWhere(AnyGC* self, AnyGC* test) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = set->_data->_storage.size() - 1; i >= 0; i--) {
            if (!_predApply(tf, set->_data->_storage[i])) {
                array_removeAt(set->_data, i);
                set->_hashGen++;
            }
        }
    }
    static void _vptr_clear(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        set->_data->_storage.clear();
        set->_hashGen++;
    }
    static AnyGC* _vptr_lookup(AnyGC* self, AnyGC* element) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            int idx = set->find(_unboxElem<T>(element));
            if (idx < 0) return nullptr;
            return _boxElem<T>(set->_data->_storage[idx]);
        } else {
            return nullptr;
        }
    }
    static void _vptr_forEach(AnyGC* self, AnyGC* action) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<void, T>*>(action);
        for (int i = 0; i < set->_data->_storage.size(); i++) tf->fnPtr(tf, _boxElem<T>(set->_data->_storage[i]));
    }
    static AnyGC* _vptr_where(AnyGC* self, AnyGC* test) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
            auto* result = new Set<T>();
            result->_data->_storage.reserve(set->_data->_storage.size());
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                if (_predApply(tf, set->_data->_storage[i])) {
                    result->_data->_storage.push_back(set->_data->_storage[i]);
                }
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static bool _vptr_any_(AnyGC* self, AnyGC* test) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (_predApply(tf, set->_data->_storage[i])) return true;
        }
        return false;
    }
    static bool _vptr_every_(AnyGC* self, AnyGC* test) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (!_predApply(tf, set->_data->_storage[i])) return false;
        }
        return true;
    }
    static AnyGC* _vptr_firstWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (_predApply(tf, set->_data->_storage[i])) return _boxElem<T>(set->_data->_storage[i]);
        }
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_lastWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        for (int i = set->_data->_storage.size() - 1; i >= 0; i--) {
            if (_predApply(tf, set->_data->_storage[i])) return _boxElem<T>(set->_data->_storage[i]);
        }
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_singleWhere(AnyGC* self, AnyGC* test, AnyGC* orElse) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
        bool foundMultiple = false;
        T found{};
        bool hasFound = false;
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (_predApply(tf, set->_data->_storage[i])) {
                if (hasFound) { foundMultiple = true; break; }
                found = set->_data->_storage[i];
                hasFound = true;
            }
        }
        if (foundMultiple) throw DartStateError("Too many elements");
        if (hasFound) return _boxElem<T>(found);
        if (orElse) {
            auto* of = static_cast<TypeFunction0<T>*>(orElse);
            return of->fnPtr(of);
        }
        throw DartStateError("No element");
    }
    static AnyGC* _vptr_reduce(AnyGC* self, AnyGC* combine) {
        auto* set = static_cast<Set*>(self);
        if (set->_data->_storage.size() == 0) throw DartStateError("No element");
        auto* cmp = static_cast<TypeFunction2<T, T, T>*>(combine);
        T value = set->_data->_storage[0];
        for (int i = 1; i < set->_data->_storage.size(); i++) value = _unboxElem<T>(cmp->fnPtr(cmp, _boxElem<T>(value), _boxElem<T>(set->_data->_storage[i])));
        return _boxElem<T>(value);
    }
    static AnyGC* _vptr_unionSet(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* o = static_cast<Set*>(other);
            auto* result = new Set<T>();
            int total = set->_data->_storage.size() + (o ? o->_data->_storage.size() : 0);
            result->_data->_storage.reserve(total);
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                result->addElem(set->_data->_storage[i]);
            }
            if (o) {
                for (int i = 0; i < o->_data->_storage.size(); i++) {
                    result->addElem(o->_data->_storage[i]);
                }
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(static_cast<Set*>(self));
        }
    }
    static AnyGC* _vptr_intersection(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* result = new Set<T>();
            auto* o = static_cast<Set*>(other);
            if (!o) return static_cast<AnyGC*>(GC::allocateLocal(result));
            result->_data->_storage.reserve(set->_data->_storage.size());
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                if (o->find(set->_data->_storage[i]) >= 0) {
                    result->_data->_storage.push_back(set->_data->_storage[i]);
                }
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_difference(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* result = new Set<T>();
            auto* o = static_cast<Set*>(other);
            result->_data->_storage.reserve(set->_data->_storage.size());
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                if (!o || o->find(set->_data->_storage[i]) < 0) {
                    result->_data->_storage.push_back(set->_data->_storage[i]);
                }
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_toList(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        auto* result = new List<T>();
        result->_data->_storage.reserve(set->_data->_storage.size());
        for (int i = 0; i < set->_data->_storage.size(); i++) result->_data->_storage.push_back(set->_data->_storage[i]);
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_toSet(AnyGC* self) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* result = new Set<T>();
            result->_data->_storage.reserve(set->_data->_storage.size());
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                result->_data->_storage.push_back(set->_data->_storage[i]);
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_followedBy(AnyGC* self, AnyGC* other) {
        if constexpr (_isEqualityComparable<T>::value) {
            return _vptr_unionSet(self, other);
        } else {
            return static_cast<AnyGC*>(static_cast<Set*>(self));
        }
    }
    static AnyGC* _vptr_take(AnyGC* self, AnyGC* count) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            int64_t n = dynAs<int64_t>(count);
            auto* result = new Set<T>();
            int end = static_cast<int>(n) < set->_data->_storage.size() ? static_cast<int>(n) : set->_data->_storage.size();
            result->_data->_storage.reserve(end);
            for (int i = 0; i < end; i++) {
                result->_data->_storage.push_back(set->_data->_storage[i]);
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_skip(AnyGC* self, AnyGC* count) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            int64_t n = dynAs<int64_t>(count);
            auto* result = new Set<T>();
            result->_data->_storage.reserve(set->_data->_storage.size() - static_cast<int>(n));
            for (int i = static_cast<int>(n); i < set->_data->_storage.size(); i++) {
                result->_data->_storage.push_back(set->_data->_storage[i]);
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_takeWhile(AnyGC* self, AnyGC* test) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
            auto* result = new Set<T>();
            result->_data->_storage.reserve(set->_data->_storage.size());
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                if (!_predApply(tf, set->_data->_storage[i])) break;
                result->_data->_storage.push_back(set->_data->_storage[i]);
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_skipWhile(AnyGC* self, AnyGC* test) {
        if constexpr (_isEqualityComparable<T>::value) {
            auto* set = static_cast<Set*>(self);
            auto* tf = static_cast<TypeFunction1<bool, T>*>(test);
            auto* result = new Set<T>();
            result->_data->_storage.reserve(set->_data->_storage.size());
            bool skipping = true;
            for (int i = 0; i < set->_data->_storage.size(); i++) {
                if (skipping && _predApply(tf, set->_data->_storage[i])) continue;
                skipping = false;
                result->_data->_storage.push_back(set->_data->_storage[i]);
            }
            return static_cast<AnyGC*>(GC::allocateLocal(result));
        } else {
            return static_cast<AnyGC*>(GC::allocateLocal(new Set()));
        }
    }
    static AnyGC* _vptr_join(AnyGC* self, AnyGC* separator) {
        auto* set = static_cast<Set*>(self);
        string result;
        string sep = separator ? dynAs<string>(separator) : string();
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if (i > 0) result += sep;
            result += dart_str(set->_data->_storage[i]);
        }
        return _box(result);
    }
    static AnyGC* _vptr_elementAt(AnyGC* self, AnyGC* index) {
        auto* set = static_cast<Set*>(self);
        return _boxElem<T>(set->_data->_storage[static_cast<int>(dynAs<int64_t>(index))]);
    }
    static AnyGC* _vptr_map(AnyGC* self, AnyGC* func) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<AnyGC*, T>*>(func);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(set->_data->_storage.size());
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            result->_data->_storage.push_back(dynAs<AnyGC*>(tf->fnPtr(tf, _boxElem(set->_data->_storage[i]))));
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_expand(AnyGC* self, AnyGC* func) {
        auto* set = static_cast<Set*>(self);
        auto* tf = static_cast<TypeFunction1<AnyGC*, T>*>(func);
        auto* result = new List<AnyGC*>();
        result->_data->_storage.reserve(set->_data->_storage.size());
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            AnyGC* inner = tf->fnPtr(tf, _boxElem(set->_data->_storage[i]));
            if (!inner) continue;
            AnyGC* it = iterator_get(inner);
            while (it && iterator_moveNext(it)) {
                result->_data->_storage.push_back(iterator_current(it));
            }
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
    static AnyGC* _vptr_cast_(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        auto* result = new Set<AnyGC*>();
        result->_data->_storage.reserve(set->_data->_storage.size());
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            result->_data->_storage.push_back(_boxElem<T>(set->_data->_storage[i]));
        }
        return GC::allocateLocal(result);
    }
    static AnyGC* _vptr_fold(AnyGC* self, AnyGC* initial, AnyGC* combine) {
        auto* set = static_cast<Set*>(self);
        auto* cmp = static_cast<TypeFunction2<AnyGC*, AnyGC*, T>*>(combine);
        AnyGC* value = initial;
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            value = cmp->fnPtr(cmp, value, _boxElem(set->_data->_storage[i]));
        }
        return value;
    }
    static AnyGC* _vptr_whereType(AnyGC* self) {
        auto* set = static_cast<Set*>(self);
        auto* result = new Set<AnyGC*>();
        result->_data->_storage.reserve(set->_data->_storage.size());
        for (int i = 0; i < set->_data->_storage.size(); i++) {
            if constexpr (std::is_pointer_v<T>) {
                result->_data->_storage.push_back(static_cast<AnyGC*>(set->_data->_storage[i]));
            }
        }
        return GC::allocateLocal(result);
    }

    // ── GC ──

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* set = static_cast<Set*>(self);
        if (set->_data) _gcEdge(set->_data, flag);
    }
};

template<typename T>
constexpr SetClassInfo<T>::SetClassInfo() {
    typeId = dart2cpp_type_id("Set");
    typeName = "Set";
    destroy = &_gcDestroy<Set<T>>;
    // Base ClassInfo fields
    toString = &Set<T>::_vptr_toString;
    get_runtimeType = &Set<T>::_vptr_runtimeType;
    get_length = &Set<T>::_vptr_length;
    eq = &Set<T>::_vptr_eq;
    get_hashCode = &Set<T>::_vptr_hashCode;
    contains = &Set<T>::_vptr_contains;
    gcMark = &Set<T>::_gcMark_impl;
    // Set-specific fields
    get_isEmpty = &Set<T>::_vptr_isEmpty;
    get_isNotEmpty = &Set<T>::_vptr_isNotEmpty;
    get_first = &Set<T>::_vptr_first;
    get_last = &Set<T>::_vptr_last;
    get_single = &Set<T>::_vptr_single;
    get_iterator = &Set<T>::_vptr_iterator;
    add = &Set<T>::_vptr_add;
    addAll = &Set<T>::_vptr_addAll;
    remove = &Set<T>::_vptr_remove;
    containsAll = &Set<T>::_vptr_containsAll;
    removeWhere = &Set<T>::_vptr_removeWhere;
    retainWhere = &Set<T>::_vptr_retainWhere;
    clear = &Set<T>::_vptr_clear;
    lookup = &Set<T>::_vptr_lookup;
    forEach = &Set<T>::_vptr_forEach;
    where = &Set<T>::_vptr_where;
    any_ = &Set<T>::_vptr_any_;
    every_ = &Set<T>::_vptr_every_;
    firstWhere = &Set<T>::_vptr_firstWhere;
    lastWhere = &Set<T>::_vptr_lastWhere;
    singleWhere = &Set<T>::_vptr_singleWhere;
    reduce = &Set<T>::_vptr_reduce;
    unionSet = &Set<T>::_vptr_unionSet;
    intersection = &Set<T>::_vptr_intersection;
    difference = &Set<T>::_vptr_difference;
    toList = &Set<T>::_vptr_toList;
    toSet = &Set<T>::_vptr_toSet;
    followedBy = &Set<T>::_vptr_followedBy;
    take = &Set<T>::_vptr_take;
    skip = &Set<T>::_vptr_skip;
    takeWhile = &Set<T>::_vptr_takeWhile;
    skipWhile = &Set<T>::_vptr_skipWhile;
    join = &Set<T>::_vptr_join;
    elementAt = &Set<T>::_vptr_elementAt;
    map = &Set<T>::_vptr_map;
    expand = &Set<T>::_vptr_expand;
    cast_ = &Set<T>::_vptr_cast_;
    fold = &Set<T>::_vptr_fold;
    whereType = &Set<T>::_vptr_whereType;
}

template<typename T>
inline constexpr SetClassInfo<T> Set<T>::_classInfo{};

// ── Type-erased collection → typed collection conversion helpers ──
// map/expand/cast/whereType dispatch returns AnyGC* pointing to a collection
// whose element type is erased. These helpers copy the elements into a properly
// typed collection using dynAs<T> for unboxing/conversion.

template<typename T>
List<T>* _typedListFromAnyGC(AnyGC* obj) {
    if (!obj) return nullptr;
    auto* src = static_cast<List<AnyGC*>*>(obj);
    auto* dst = new List<T>();
    dst->_data->_storage.reserve(src->_data->_storage.size());
    for (int i = 0; i < src->_data->_storage.size(); i++) {
        dst->_data->_storage.push_back(dynAs<T>(src->_data->_storage[i]));
    }
    return GC::allocateLocal(dst);
}

template<typename T>
Set<T>* _typedSetFromAnyGC(AnyGC* obj) {
    if (!obj) return nullptr;
    auto* src = static_cast<Set<AnyGC*>*>(obj);
    auto* dst = new Set<T>();
    dst->_data->_storage.reserve(src->_data->_storage.size());
    for (int i = 0; i < src->_data->_storage.size(); i++) {
        dst->_data->_storage.push_back(dynAs<T>(src->_data->_storage[i]));
    }
    return GC::allocateLocal(dst);
}

template<typename K, typename V>
Map<K, V>* _typedMapFromAnyGC(AnyGC* obj) {
    if (!obj) return nullptr;
    auto* src = static_cast<Map<AnyGC*, AnyGC*>*>(obj);
    auto* dst = new Map<K, V>();
    int n = src->_keys->_storage.size();
    dst->_keys->_storage.reserve(n);
    dst->_values->_storage.reserve(n);
    for (int i = 0; i < n; i++) {
        dst->_keys->_storage.push_back(dynAs<K>(src->_keys->_storage[i]));
        dst->_values->_storage.push_back(dynAs<V>(src->_values->_storage[i]));
    }
    return GC::allocateLocal(dst);
}

// ── List 延迟实现（依赖 Map / Set 完整类型） ──

template<typename T>
AnyGC* List<T>::_vptr_asMap(AnyGC* self) {
    if constexpr (_isMapEntry<T>::value) {
        return nullptr;
    } else {
        auto* list = static_cast<List*>(self);
        auto* result = new Map<int, T>();
        int n = list->_data->_storage.size();
        result->_keys->_storage.reserve(n);
        result->_values->_storage.reserve(n);
        for (int i = 0; i < n; i++) {
            result->_keys->_storage.push_back(i);
            result->_values->_storage.push_back(list->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    }
}

template<typename T>
AnyGC* List<T>::_vptr_toSet(AnyGC* self) {
    if constexpr (_isEqualityComparable<T>::value) {
        auto* list = static_cast<List*>(self);
        auto* result = new Set<T>();
        result->_data->_storage.reserve(list->_data->_storage.size());
        for (int i = 0; i < list->_data->_storage.size(); i++) {
            result->addElem(list->_data->_storage[i]);
        }
        return static_cast<AnyGC*>(GC::allocateLocal(result));
    } else {
        return static_cast<AnyGC*>(Set<T>::empty());
    }
}

// 具体 List/Map 的下标读写。静态类型已知时生成代码走这里，避免 ClassInfo 间接调用和装箱。

template<typename I>
inline int64_t _collectionIndex(I&& index) {
    using D = std::decay_t<I>;
    if constexpr (std::is_pointer_v<D> &&
                  (std::is_same_v<D, AnyGC*> ||
                   std::is_base_of_v<AnyGC, std::remove_pointer_t<D>>)) {
        return dynAs<int64_t>(static_cast<AnyGC*>(index));
    } else {
        return static_cast<int64_t>(index);
    }
}

template<typename T, typename V>
inline T _collectionStore(V&& value) {
    using D = std::decay_t<V>;
    if constexpr (std::is_same_v<D, T>) {
        return std::forward<V>(value);
    } else if constexpr (std::is_pointer_v<D> &&
                         (std::is_same_v<D, AnyGC*> ||
                          std::is_base_of_v<AnyGC, std::remove_pointer_t<D>>)) {
        return _unboxElem<T>(static_cast<AnyGC*>(value));
    } else if constexpr (std::is_pointer_v<T>) {
        return static_cast<T>(_box(value));
    } else {
        return T(std::forward<V>(value));
    }
}

template<typename T, typename I>
inline T list_at(List<T>* xs, I&& index) {
    return (*xs->_data)[_collectionIndex(std::forward<I>(index))];
}

template<typename T, typename I, typename V>
inline void list_put(List<T>* xs, I&& index, V&& value) {
    // 写入值可能装箱并触发 GC，钉住 xs，避免参数槽里的指针被拷走。
    GC::RootPin pin(xs);
    int64_t i = _collectionIndex(std::forward<I>(index));
    T stored = _collectionStore<T>(std::forward<V>(value));
    (*xs->_data)[i] = std::move(stored);
}

template<typename K, typename V, typename Key>
inline V map_at(Map<K, V>* m, Key&& key) {
    GC::RootPin pin(m);
    int idx = m->find(_collectionStore<K>(std::forward<Key>(key)));
    if (idx < 0) {
        if constexpr (std::is_pointer_v<V>) return nullptr;
        else return V{};
    }
    return m->_values->_storage[idx];
}

/// map[key] == null：缺键为真；指针值再看是不是空指针。0 / "" 不算 null。
template<typename K, typename V, typename Key>
inline bool map_at_is_null(Map<K, V>* m, Key&& key) {
    if (!m) return true;
    GC::RootPin pin(m);
    int idx = m->find(_collectionStore<K>(std::forward<Key>(key)));
    if (idx < 0) return true;
    if constexpr (std::is_pointer_v<V>) return m->_values->_storage[idx] == nullptr;
    else return false;
}

template<typename K, typename V, typename Key, typename Val>
inline void map_put(Map<K, V>* m, Key&& key, Val&& val) {
    GC::RootPin pin(m);
    K k = _collectionStore<K>(std::forward<Key>(key));
    V v = _collectionStore<V>(std::forward<Val>(val));
    m->set(std::move(k), std::move(v));
}

#endif  // DART2CPP_COLLECTIONS_H
