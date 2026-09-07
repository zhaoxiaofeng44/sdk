// dart2cpp_box.cpp — Box 类型 ClassInfo 分发方法实现。
// 声明见 dart2cpp_box.h；_box / dynAs / _boxElem 等装箱热路径保持头内 inline。

#include "dart2cpp_lowered.h"

// ── IntBox ──

AnyGC* IntBox::_vptr_toString(AnyGC* self) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(static_cast<IntBox*>(self)->value));
    return _box(string(buf));
}
AnyGC* IntBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("int"));
}
int64_t IntBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    int64_t a = static_cast<IntBox*>(self)->value;
    int64_t b = dynAs<int64_t>(other);
    return static_cast<int64_t>(a > b ? 1 : (a < b ? -1 : 0));
}
bool IntBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<IntBox*>(self)->value == dynAs<int64_t>(other);
}
int64_t IntBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<int64_t>{}(static_cast<IntBox*>(self)->value));
}

// ── DoubleBox ──

AnyGC* DoubleBox::_vptr_toString(AnyGC* self) {
    std::ostringstream oss;
    oss << static_cast<DoubleBox*>(self)->value;
    return _box(oss.str());
}
AnyGC* DoubleBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("double"));
}
int64_t DoubleBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    double a = static_cast<DoubleBox*>(self)->value;
    double b = dynAs<double>(other);
    return static_cast<int64_t>(a > b ? 1 : (a < b ? -1 : 0));
}
bool DoubleBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<DoubleBox*>(self)->value == dynAs<double>(other);
}
int64_t DoubleBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<double>{}(static_cast<DoubleBox*>(self)->value));
}

// ── BoolBox ──

AnyGC* BoolBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<BoolBox*>(self)->value ? "true" : "false");
}
AnyGC* BoolBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("bool"));
}
int64_t BoolBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    bool a = static_cast<BoolBox*>(self)->value;
    bool b = dynAs<bool>(other);
    return static_cast<int64_t>(a == b ? 0 : (a ? 1 : -1));
}
bool BoolBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<BoolBox*>(self)->value == dynAs<bool>(other);
}
int64_t BoolBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(static_cast<BoolBox*>(self)->value ? 1 : 0);
}

// ── StringBox ──

AnyGC* StringBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<StringBox*>(self)->value);
}
AnyGC* StringBox::_vptr_runtimeType(AnyGC*) {
    return _box(string("String"));
}
AnyGC* StringBox::_vptr_toUpperCase(AnyGC* self) {
    return _box(string_toUpper(static_cast<StringBox*>(self)->value));
}
AnyGC* StringBox::_vptr_toLowerCase(AnyGC* self) {
    return _box(string_toLower(static_cast<StringBox*>(self)->value));
}
bool StringBox::_vptr_contains(AnyGC* self, AnyGC* other) {
    return static_cast<StringBox*>(self)->value.find(dynAs<string>(other)) != string::npos;
}
int64_t StringBox::_vptr_length(AnyGC* self) {
    return static_cast<int64_t>(static_cast<StringBox*>(self)->value.size());
}
AnyGC* StringBox::_vptr_trim(AnyGC* self) {
    return _box(string_trim(static_cast<StringBox*>(self)->value));
}
AnyGC* StringBox::_vptr_trimLeft(AnyGC* self) {
    return _box(string_trimLeft(static_cast<StringBox*>(self)->value));
}
AnyGC* StringBox::_vptr_trimRight(AnyGC* self) {
    return _box(string_trimRight(static_cast<StringBox*>(self)->value));
}
AnyGC* StringBox::_vptr_replaceFirst(AnyGC* self, AnyGC* from, AnyGC* to, AnyGC* start) {
    const auto& s = static_cast<StringBox*>(self)->value;
    int64_t st = start ? dynAs<int64_t>(start) : 0;
    return _box(string_replaceFirst(s, dynAs<string>(from), dynAs<string>(to), st));
}
AnyGC* StringBox::_vptr_replaceRange(AnyGC* self, AnyGC* start, AnyGC* end, AnyGC* replacement) {
    const auto& s = static_cast<StringBox*>(self)->value;
    return _box(string_replaceRange(s, dynAs<int64_t>(start), dynAs<int64_t>(end), dynAs<string>(replacement)));
}
AnyGC* StringBox::_vptr_padLeft(AnyGC* self, AnyGC* width, AnyGC* padding) {
    const auto& s = static_cast<StringBox*>(self)->value;
    string pad = padding ? dynAs<string>(padding) : string(" ");
    return _box(string_padLeft(s, dynAs<int64_t>(width), pad));
}
AnyGC* StringBox::_vptr_padRight(AnyGC* self, AnyGC* width, AnyGC* padding) {
    const auto& s = static_cast<StringBox*>(self)->value;
    string pad = padding ? dynAs<string>(padding) : string(" ");
    return _box(string_padRight(s, dynAs<int64_t>(width), pad));
}
int64_t StringBox::_vptr_lastIndexOf(AnyGC* self, AnyGC* pattern, AnyGC* start) {
    const auto& s = static_cast<StringBox*>(self)->value;
    int64_t st = start ? dynAs<int64_t>(start) : static_cast<int64_t>(s.size()) - 1;
    return string_lastIndexOf(s, dynAs<string>(pattern), st);
}
int64_t StringBox::_vptr_codeUnitAt(AnyGC* self, AnyGC* index) {
    const auto& s = static_cast<StringBox*>(self)->value;
    return string_codeUnitAt(s, dynAs<int64_t>(index));
}
int64_t StringBox::_vptr_compareTo(AnyGC* self, AnyGC* other) {
    const auto& a = static_cast<StringBox*>(self)->value;
    string b = dynAs<string>(other);
    return static_cast<int64_t>(a.compare(b));
}
bool StringBox::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<StringBox*>(self)->value == dynAs<string>(other);
}
int64_t StringBox::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<string>{}(static_cast<StringBox*>(self)->value));
}

// ── TupleBox ──

AnyGC* TupleBox::_vptr_toString(AnyGC* self) {
    return _box(static_cast<TupleBox*>(self)->str);
}
AnyGC* TupleBox::_vptr_runtimeType(AnyGC* self) {
    return _box(string("Record"));
}
