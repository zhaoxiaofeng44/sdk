// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_BOX_H
#define DART2CPP_BOX_H

#include "dart2cpp_gc.h"

// ============================================================================
// 5. Box 类型 — 闭包捕获引用语义
// ============================================================================

// Forward declarations for string helpers used in StringBox ClassInfo dispatch
inline string string_toUpper(const string& s);
inline string string_toLower(const string& s);
inline string string_trim(const string& s);
inline string string_trimLeft(const string& s);
inline string string_trimRight(const string& s);
inline string string_replaceFirst(const string& s, const string& from, const string& to, int64_t start);
inline string string_replaceRange(const string& s, int64_t start, int64_t end, const string& replacement);
inline string string_padLeft(const string& s, int64_t width, const string& padding);
inline string string_padRight(const string& s, int64_t width, const string& padding);
inline int64_t string_lastIndexOf(const string& s, const string& pattern, int64_t start);
inline int64_t string_codeUnitAt(const string& s, int64_t index);
inline string string_fromCharCode(int64_t code);
inline string string_fromCharCodes(AnyGC* list);
inline string double_toStringAsExponential(double value, int64_t fracDigits);

// ClassInfo subclasses — 无运行期构造函数，静态实例用 constexpr 聚合赋值
struct IntBoxClassInfo : ClassInfo {};
struct DoubleBoxClassInfo : ClassInfo {};
struct BoolBoxClassInfo : ClassInfo {};
struct StringBoxClassInfo : ClassInfo {};

struct IntBox : AnyGC {
    int64_t value;
    static const IntBoxClassInfo _classInfo;
    IntBox(int64_t v) : value(v) { AnyGC::_classInfo = &IntBox::_classInfo; GC::allocateLocal(this); }
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC*);
    static int64_t _vptr_compareTo(AnyGC* self, AnyGC* other);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

struct DoubleBox : AnyGC {
    double value;
    static const DoubleBoxClassInfo _classInfo;
    DoubleBox(double v) : value(v) { AnyGC::_classInfo = &DoubleBox::_classInfo; GC::allocateLocal(this); }
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC*);
    static int64_t _vptr_compareTo(AnyGC* self, AnyGC* other);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

struct BoolBox : AnyGC {
    bool value;
    static const BoolBoxClassInfo _classInfo;
    BoolBox(bool v) : value(v) { AnyGC::_classInfo = &BoolBox::_classInfo; GC::allocateLocal(this); }
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC*);
    static int64_t _vptr_compareTo(AnyGC* self, AnyGC* other);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

struct StringBox : AnyGC {
    string value;
    static const StringBoxClassInfo _classInfo;
    StringBox(const string& v) : value(v) { AnyGC::_classInfo = &StringBox::_classInfo; GC::allocateLocal(this); }
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC*);
    static AnyGC* _vptr_toUpperCase(AnyGC* self);
    static AnyGC* _vptr_toLowerCase(AnyGC* self);
    static bool _vptr_contains(AnyGC* self, AnyGC* other);
    static int64_t _vptr_length(AnyGC* self);
    static AnyGC* _vptr_trim(AnyGC* self);
    static AnyGC* _vptr_trimLeft(AnyGC* self);
    static AnyGC* _vptr_trimRight(AnyGC* self);
    static AnyGC* _vptr_replaceFirst(AnyGC* self, AnyGC* from, AnyGC* to, AnyGC* start);
    static AnyGC* _vptr_replaceRange(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* replacement);
    static AnyGC* _vptr_padLeft(AnyGC* self, AnyGC* width, AnyGC* padding);
    static AnyGC* _vptr_padRight(AnyGC* self, AnyGC* width, AnyGC* padding);
    static int64_t _vptr_lastIndexOf(AnyGC* self, AnyGC* pattern, AnyGC* start);
    static int64_t _vptr_codeUnitAt(AnyGC* self, AnyGC* index);
    static int64_t _vptr_compareTo(AnyGC* self, AnyGC* other);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

// TupleBox — wraps std::tuple* as an AnyGC for record types (Dart records)
struct TupleBoxClassInfo : ClassInfo {};
struct TupleBox : AnyGC {
    static const TupleBoxClassInfo _classInfo;
    void* data;
    string str;
    TupleBox(void* d, string s) : data(d), str(std::move(s)) {
        AnyGC::_classInfo = &_classInfo;
        GC::allocateLocal(this);
    }

    // ── ClassInfo dispatch (defined after _box is available) ──
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

inline constexpr InheritNode _inh_TupleBox = { &TupleBox::_classInfo, nullptr };
inline constexpr TupleBoxClassInfo TupleBox::_classInfo = []() constexpr {
    TupleBoxClassInfo ci{};
    ci.typeName = "Record";
    ci.destroy = &_gcDestroy<TupleBox>;
    ci.gcMark = &TupleBox::_gcMark_impl;
    ci.toString = &TupleBox::_vptr_toString;
    ci.get_runtimeType = &TupleBox::_vptr_runtimeType;
    ci.inherits = &_inh_TupleBox;
    return ci;
}();

// ── Type traits used by collection _vptr methods ──
template<typename, typename = void>
struct _isEqualityComparable : std::false_type {};
template<typename U>
struct _isEqualityComparable<U, std::void_t<decltype(std::declval<U>() == std::declval<U>())>> : std::true_type {};
template<typename, typename = void>
struct _isLessThanComparable : std::false_type {};
template<typename U>
struct _isLessThanComparable<U, std::void_t<decltype(std::declval<U>() < std::declval<U>())>> : std::true_type {};

// ============================================================================
// _box — universal boxing helper (replaces AnyPtr::fromAuto)
// ============================================================================

inline AnyGC* _box(AnyGC* v) { return v; }
inline AnyGC* _box(std::nullptr_t) { return nullptr; }
inline AnyGC* _box(int64_t v) { return GC::allocateLocal(new IntBox(v)); }
inline AnyGC* _box(int v) { return GC::allocateLocal(new IntBox(static_cast<int64_t>(v))); }
inline AnyGC* _box(double v) { return GC::allocateLocal(new DoubleBox(v)); }
inline AnyGC* _box(bool v) { return GC::allocateLocal(new BoolBox(v)); }
inline AnyGC* _box(const string& v) { return GC::allocateLocal(new StringBox(v)); }
// std::string 边界值（std::to_string / oss.str() 等）直接装箱为 StringBox
inline AnyGC* _box(const std::string& v) { return GC::allocateLocal(new StringBox(string(v.data(), v.size()))); }
inline AnyGC* _box(const char* v) { return GC::allocateLocal(new StringBox(string(v))); }

// _vptrRet — vptr wrapper return helper: unboxes AnyGC* or returns raw value directly
template<typename R, typename T>
R _vptrRet(T v) {
    if constexpr (std::is_pointer_v<T>) {
        return dynAs<R>(v);
    } else {
        return v;
    }
}

// _box overload for DartException — converts to StringBox
inline AnyGC* _box(const DartException& v) {
    return GC::allocateLocal(new StringBox(v.message));
}

/// _anyToString — convert AnyGC* to string (null-safe)
inline string _anyToString(AnyGC* val) {
    if (!val) return "null";
    if (val->_classInfo && val->_classInfo->toString) {
        return dynAs<string>(val->_classInfo->toString(val));
    }
    if (val->_classInfo && val->_classInfo->typeName && val->_classInfo->typeName[0])
        return _ciTypeNameStr(val->_classInfo);
    return "Instance";
}

// ── Box type ClassInfo method definitions (after _box is available) ──

inline AnyGC* IntBox::_vptr_toString(AnyGC* self) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(static_cast<IntBox*>(self)->value));
    return _box(string(buf));
}
inline AnyGC* IntBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("int"));
}
inline int64_t IntBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    int64_t a = static_cast<IntBox*>(self)->value;
    int64_t b = dynAs<int64_t>(other);
    return static_cast<int64_t>(a > b ? 1 : (a < b ? -1 : 0));
}
inline bool IntBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<IntBox*>(self)->value == dynAs<int64_t>(other);
}
inline int64_t IntBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<int64_t>{}(static_cast<IntBox*>(self)->value));
}

inline AnyGC* DoubleBox::_vptr_toString(AnyGC* self) {
    std::ostringstream oss;
    oss << static_cast<DoubleBox*>(self)->value;
    return _box(oss.str());
}
inline AnyGC* DoubleBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("double"));
}
inline int64_t DoubleBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    double a = static_cast<DoubleBox*>(self)->value;
    double b = dynAs<double>(other);
    return static_cast<int64_t>(a > b ? 1 : (a < b ? -1 : 0));
}
inline bool DoubleBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<DoubleBox*>(self)->value == dynAs<double>(other);
}
inline int64_t DoubleBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<double>{}(static_cast<DoubleBox*>(self)->value));
}

inline AnyGC* BoolBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<BoolBox*>(self)->value ? "true" : "false");
}
inline AnyGC* BoolBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("bool"));
}
inline int64_t BoolBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    bool a = static_cast<BoolBox*>(self)->value;
    bool b = dynAs<bool>(other);
    return static_cast<int64_t>(a == b ? 0 : (a ? 1 : -1));
}
inline bool BoolBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<BoolBox*>(self)->value == dynAs<bool>(other);
}
inline int64_t BoolBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(static_cast<BoolBox*>(self)->value ? 1 : 0);
}

inline AnyGC* StringBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<StringBox*>(self)->value);
}
inline AnyGC* StringBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("String"));
}
inline AnyGC* StringBox::_vptr_toUpperCase(AnyGC* self) {
    return _box(string_toUpper(static_cast<StringBox*>(self)->value));
}
inline AnyGC* StringBox::_vptr_toLowerCase(AnyGC* self) {
    return _box(string_toLower(static_cast<StringBox*>(self)->value));
}
inline bool StringBox::_vptr_contains(AnyGC* self, AnyGC* other) {
    return static_cast<StringBox*>(self)->value.find(dynAs<string>(other)) != string::npos;
}
inline int64_t StringBox::_vptr_length(AnyGC* self) {
    return static_cast<int64_t>(static_cast<StringBox*>(self)->value.size());
}
inline AnyGC* StringBox::_vptr_trim(AnyGC* self) {
    return _box(string_trim(static_cast<StringBox*>(self)->value));
}
inline AnyGC* StringBox::_vptr_trimLeft(AnyGC* self) {
    return _box(string_trimLeft(static_cast<StringBox*>(self)->value));
}
inline AnyGC* StringBox::_vptr_trimRight(AnyGC* self) {
    return _box(string_trimRight(static_cast<StringBox*>(self)->value));
}
inline AnyGC* StringBox::_vptr_replaceFirst(AnyGC* self, AnyGC* from, AnyGC* to, AnyGC* start) {
    const auto& s = static_cast<StringBox*>(self)->value;
    int64_t st = start ? dynAs<int64_t>(start) : 0;
    return _box(string_replaceFirst(s, dynAs<string>(from), dynAs<string>(to), st));
}
inline AnyGC* StringBox::_vptr_replaceRange(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* replacement) {
    const auto& s = static_cast<StringBox*>(self)->value;
    return _box(string_replaceRange(s, dynAs<int64_t>(start), dynAs<int64_t>(end), dynAs<string>(replacement)));
}
inline AnyGC* StringBox::_vptr_padLeft(AnyGC* self, AnyGC* width, AnyGC* padding) {
    const auto& s = static_cast<StringBox*>(self)->value;
    string pad = padding ? dynAs<string>(padding) : string(" ");
    return _box(string_padLeft(s, dynAs<int64_t>(width), pad));
}
inline AnyGC* StringBox::_vptr_padRight(AnyGC* self, AnyGC* width, AnyGC* padding) {
    const auto& s = static_cast<StringBox*>(self)->value;
    string pad = padding ? dynAs<string>(padding) : string(" ");
    return _box(string_padRight(s, dynAs<int64_t>(width), pad));
}
inline int64_t StringBox::_vptr_lastIndexOf(AnyGC* self, AnyGC* pattern, AnyGC* start) {
    const auto& s = static_cast<StringBox*>(self)->value;
    int64_t st = start ? dynAs<int64_t>(start) : static_cast<int64_t>(s.size()) - 1;
    return string_lastIndexOf(s, dynAs<string>(pattern), st);
}
inline int64_t StringBox::_vptr_codeUnitAt(AnyGC* self, AnyGC* index) {
    const auto& s = static_cast<StringBox*>(self)->value;
    return string_codeUnitAt(s, dynAs<int64_t>(index));
}
inline int64_t StringBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    const auto& a = static_cast<StringBox*>(self)->value;
    string b = dynAs<string>(other);
    return static_cast<int64_t>(a.compare(b));
}
inline bool StringBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<StringBox*>(self)->value == dynAs<string>(other);
}
inline int64_t StringBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<string>{}(static_cast<StringBox*>(self)->value));
}

// ── Box ClassInfo 编译期初始化 — box 只持有 value，方法分发由调用点 inline 判定 ──

inline constexpr InheritNode _inh_IntBox = { &IntBox::_classInfo, nullptr };
inline constexpr InheritNode _inh_DoubleBox = { &DoubleBox::_classInfo, nullptr };
inline constexpr InheritNode _inh_BoolBox = { &BoolBox::_classInfo, nullptr };
inline constexpr InheritNode _inh_StringBox = { &StringBox::_classInfo, nullptr };

inline constexpr IntBoxClassInfo IntBox::_classInfo = []() constexpr {
    IntBoxClassInfo ci{};
    ci.typeName = "int";
    ci.destroy = &_gcDestroy<IntBox>;
    ci.gcMark = &IntBox::_gcMark_impl;
    ci.toString = &IntBox::_vptr_toString;
    ci.get_runtimeType = &IntBox::_vptr_runtimeType;
    ci.compareTo = &IntBox::_vptr_compareTo;
    ci.eq = &IntBox::_vptr_eq;
    ci.get_hashCode = &IntBox::_vptr_hashCode;
    ci.inherits = &_inh_IntBox;
    return ci;
}();

inline constexpr DoubleBoxClassInfo DoubleBox::_classInfo = []() constexpr {
    DoubleBoxClassInfo ci{};
    ci.typeName = "double";
    ci.destroy = &_gcDestroy<DoubleBox>;
    ci.gcMark = &DoubleBox::_gcMark_impl;
    ci.toString = &DoubleBox::_vptr_toString;
    ci.get_runtimeType = &DoubleBox::_vptr_runtimeType;
    ci.compareTo = &DoubleBox::_vptr_compareTo;
    ci.eq = &DoubleBox::_vptr_eq;
    ci.get_hashCode = &DoubleBox::_vptr_hashCode;
    ci.inherits = &_inh_DoubleBox;
    return ci;
}();

inline constexpr BoolBoxClassInfo BoolBox::_classInfo = []() constexpr {
    BoolBoxClassInfo ci{};
    ci.typeName = "bool";
    ci.destroy = &_gcDestroy<BoolBox>;
    ci.gcMark = &BoolBox::_gcMark_impl;
    ci.toString = &BoolBox::_vptr_toString;
    ci.get_runtimeType = &BoolBox::_vptr_runtimeType;
    ci.compareTo = &BoolBox::_vptr_compareTo;
    ci.eq = &BoolBox::_vptr_eq;
    ci.get_hashCode = &BoolBox::_vptr_hashCode;
    ci.inherits = &_inh_BoolBox;
    return ci;
}();

inline constexpr StringBoxClassInfo StringBox::_classInfo = []() constexpr {
    StringBoxClassInfo ci{};
    ci.typeName = "String";
    ci.destroy = &_gcDestroy<StringBox>;
    ci.gcMark = &StringBox::_gcMark_impl;
    ci.toString = &StringBox::_vptr_toString;
    ci.get_runtimeType = &StringBox::_vptr_runtimeType;
    ci.toUpperCase = &StringBox::_vptr_toUpperCase;
    ci.toLowerCase = &StringBox::_vptr_toLowerCase;
    ci.contains = &StringBox::_vptr_contains;
    ci.get_length = &StringBox::_vptr_length;
    ci.trim = &StringBox::_vptr_trim;
    ci.trimLeft = &StringBox::_vptr_trimLeft;
    ci.trimRight = &StringBox::_vptr_trimRight;
    ci.replaceFirst = &StringBox::_vptr_replaceFirst;
    ci.replaceRange = &StringBox::_vptr_replaceRange;
    ci.padLeft = &StringBox::_vptr_padLeft;
    ci.padRight = &StringBox::_vptr_padRight;
    ci.lastIndexOf = &StringBox::_vptr_lastIndexOf;
    ci.codeUnitAt = &StringBox::_vptr_codeUnitAt;
    ci.compareTo = &StringBox::_vptr_compareTo;
    ci.eq = &StringBox::_vptr_eq;
    ci.get_hashCode = &StringBox::_vptr_hashCode;
    ci.inherits = &_inh_StringBox;
    return ci;
}();

// ============================================================================
// dynAs<T> — 类型安全转换：拆箱 + 向下转型
// ============================================================================

/// 将 AnyGC* 对象转换为目标类型 T。
/// 自动处理基本类型的拆箱（IntBox → int64_t 等）和 AnyGC 子类的向下转型。
template<typename T>
T dynAs(AnyGC* obj) {
    if (!obj) {
        if constexpr (std::is_pointer_v<T>) return nullptr;
        else return T{};
    }
    if constexpr (std::is_same_v<T, int64_t>) {
        const ClassInfo* ci = obj->_classInfo;
        if (ci == &IntBox::_classInfo) return static_cast<IntBox*>(obj)->value;
        if (ci == &DoubleBox::_classInfo) return static_cast<int64_t>(static_cast<DoubleBox*>(obj)->value);
        return 0;
    }
    else if constexpr (std::is_same_v<T, double>) {
        const ClassInfo* ci = obj->_classInfo;
        if (ci == &DoubleBox::_classInfo) return static_cast<DoubleBox*>(obj)->value;
        if (ci == &IntBox::_classInfo) return static_cast<double>(static_cast<IntBox*>(obj)->value);
        return 0.0;
    }
    else if constexpr (std::is_same_v<T, bool>) {
        const ClassInfo* ci = obj->_classInfo;
        if (ci == &BoolBox::_classInfo) return static_cast<BoolBox*>(obj)->value;
        return false;
    }
    else if constexpr (std::is_same_v<T, string>) {
        if (obj->_classInfo == &StringBox::_classInfo) return static_cast<StringBox*>(obj)->value;
        if (obj->_classInfo && obj->_classInfo->toString) {
            return dynAs<string>(obj->_classInfo->toString(obj));
        }
        if (obj->_classInfo && obj->_classInfo->typeName && obj->_classInfo->typeName[0])
            return _ciTypeNameStr(obj->_classInfo);
        return "Instance";
    }
    else if constexpr (std::is_pointer_v<T>) {
        return static_cast<T>(obj);
    }
    else if constexpr (std::is_integral_v<T>) {
        // int/int32_t 等整型（如 Map<int, V> 的键）经 IntBox 装箱，统一经 int64_t 拆箱
        return static_cast<T>(dynAs<int64_t>(obj));
    }
    else {
        // 值类型仅剩整型/浮点/bool/string（上面已覆盖）；
        // 其余类型一律 AnyGC 指针语义（ValueBox 已移除），正常不会走到这里
        return T{};
    }
}

// ============================================================================
// 6. TypeFunction 层级 — 可调用闭包基类（可变参数模板）
// ============================================================================

// TypeFunction — 可调用闭包基类。
// 子类 TypeFunctionN 持有唯一函数指针：
//   fnPtr: AnyGC*(*)(AnyGC*, AnyGC*...) — 全擦除约定：所有对象一律 AnyGC*
//          （值类型经 _box/_boxElem 装箱），返回 AnyGC*，调用方按需 dynAs/_unboxElem
//          拆箱。调度与直接调用统一走这一条路径，签名全局统一。
struct TypeFunction : AnyGC {};

// _box overload for TypeFunction* — must appear after TypeFunction definition
// so static_cast (not reinterpret_cast) can be used.
inline AnyGC* _box(TypeFunction* v) { return static_cast<AnyGC*>(v); }

// TypeFunctionN<R, Args...> — function wrapper.
// fnPtr 为全擦除签名（每个类型参数对应一个 AnyGC* 形参，返回 AnyGC*）。
// R/Args 仅保留用于类型标注，调用一律经 fnPtr。

// General template (3+ args)
template<typename R, typename... Args>
struct TypeFunctionN : TypeFunction {
    template<typename> using _Any = AnyGC*;
    using FnPtr = AnyGC*(*)(AnyGC*, _Any<Args>...);
    FnPtr fnPtr = nullptr;
};

// 0-arg specialization
template<typename R>
struct TypeFunctionN<R> : TypeFunction {
    using FnPtr = AnyGC*(*)(AnyGC*);
    FnPtr fnPtr = nullptr;
};

// 1-arg specialization
template<typename R, typename A>
struct TypeFunctionN<R, A> : TypeFunction {
    using FnPtr = AnyGC*(*)(AnyGC*, AnyGC*);
    FnPtr fnPtr = nullptr;
};

// 2-arg specialization
template<typename R, typename A1, typename A2>
struct TypeFunctionN<R, A1, A2> : TypeFunction {
    using FnPtr = AnyGC*(*)(AnyGC*, AnyGC*, AnyGC*);
    FnPtr fnPtr = nullptr;
};

// 向后兼容的类型别名（保持 TypeFunction0-16 的命名）
template<typename R>
using TypeFunction0 = TypeFunctionN<R>;

template<typename R, typename T1>
using TypeFunction1 = TypeFunctionN<R, T1>;

template<typename R, typename T1, typename T2>
using TypeFunction2 = TypeFunctionN<R, T1, T2>;

// ── _boxElem / _unboxElem — element boxing/unboxing for collection _vptr_* methods ──

/// Box an element value to AnyGC*. For pointer types, the pointer IS an AnyGC*
/// (static_cast, no wrapping). For value types, delegates to _box.
template<typename U>
AnyGC* _boxElem(U value) {
    if constexpr (std::is_pointer_v<U>) {
        return static_cast<AnyGC*>(value);
    } else {
        return _box(std::move(value));
    }
}

/// Unbox AnyGC* to element type U. Inverse of _boxElem.
template<typename U>
U _unboxElem(AnyGC* ptr) {
    if (!ptr) {
        if constexpr (std::is_pointer_v<U>) return nullptr;
        else return U{};
    }
    if constexpr (std::is_same_v<U, int64_t>) return dynAs<int64_t>(ptr);
    else if constexpr (std::is_same_v<U, double>) return dynAs<double>(ptr);
    else if constexpr (std::is_same_v<U, bool>) return dynAs<bool>(ptr);
    else if constexpr (std::is_same_v<U, string>) return dynAs<string>(ptr);
    else if constexpr (std::is_pointer_v<U>) return static_cast<U>(ptr);
    else if constexpr (std::is_integral_v<U>) return static_cast<U>(dynAs<int64_t>(ptr));
    else {
        // 非指针非基础值类型不应再出现（一律指针语义，ValueBox 已移除）
        static_assert(!sizeof(U), "_unboxElem: unsupported value type; use AnyGC pointer types");
        return U{};
    }
}

/// 谓词调用：装箱实参 → fnPtr → 拆箱为 bool（集合 where/any/every 等共用）
template<typename U>
inline bool _predApply(TypeFunction1<bool, U>* tf, const U& value) {
    return dynAs<bool>(tf->fnPtr(tf, _boxElem<U>(value)));
}

// ── TupleBox _vptr_* definitions (deferred until _box available) ──
inline AnyGC* TupleBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<TupleBox*>(self)->str);
}
inline AnyGC* TupleBox::_vptr_runtimeType(AnyGC* self) {
    return _box(string("Record"));
}

#endif  // DART2CPP_BOX_H
