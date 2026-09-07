// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_STRING_OPS_H
#define DART2CPP_STRING_OPS_H

#include "dart2cpp_collections.h"

// ============================================================================
// 10. 辅助函数
// ============================================================================

/// dart_is<T> — 运行时类型检查（通过 _classInfo 父链遍历）
template<typename T>
bool dart_is(AnyGC* obj) {
    return _isInstanceOf(obj, &T::_classInfo);
}

// dart_isNull — 类型安全的 null 检查（适用于指针和值类型）
template<typename T>
inline bool dart_isNull(const T& v) {
    if constexpr (std::is_pointer_v<T>) return v == nullptr;
    else return false;
}
template<typename T>
inline bool dart_isNull(T* v) { return v == nullptr; }
inline bool dart_isNull(std::nullptr_t) { return true; }

// _toStr 重载集（必须在 dart_str 模板之前声明；非模板重载定义见 dart2cpp_string_ops.cpp）
string _toStr(int64_t v);
string _toStr(int v);
string _toStr(double v);
string _toStr(bool v);
string _toStr(const string& v);
string _toStr(const char* v);
string _toStr(const std::string& v);
string _toStr(AnyGC* v);
string _toStr(TypeFunction* v);
string _toStr(const DartException& e);
string _toStr(std::nullptr_t);
string _toStr(const ReachabilityError& v);
// 指针类型 _toStr — 处理任意指针（List*, Map* 等）
template<typename T>
inline typename std::enable_if<std::is_base_of<AnyGC, T>::value, string>::type
_toStr(T* v) {
    if (!v) return "null";
    const ClassInfo* ci = v->AnyGC::_classInfo;
    if (ci && ci->toString) {
        return dynAs<string>(ci->toString(v));
    }
    if (ci && ci->typeName && ci->typeName[0]) return _ciTypeNameStr(ci);
    return "Instance";
}

// _toStr for MapEntry (value type, not pointer)
template<typename K, typename V>
inline string _toStr(const MapEntry<K, V>& entry) {
    return "MapEntry(" + _toStr(entry.key) + ": " + _toStr(entry.value) + ")";
}

/// dart_str — 字符串插值辅助（可变参数拼接；直接走 string 拼接，免 ostringstream 中转拷贝）
template<typename... Args>
string dart_str(Args&&... args) {
    string result;
    (void)(int[]){0, ((result += _toStr(std::forward<Args>(args))), 0)...};
    return result;
}

// ============================================================================
// 11. String 方法辅助
// ============================================================================

// string_* / int_toRadixString / double_toStringAs* — 定义见 dart2cpp_string_ops.cpp

string string_toUpper(const string& s);

string string_toLower(const string& s);

string string_trim(const string& s);

List<string>* string_split(const string& s, const string& delimiter);

string string_replaceAll(const string& s, const string& from, const string& to);

string string_replaceFirst(const string& s, const string& from, const string& to, int64_t start);

string string_replaceRange(const string& s, int64_t start, int64_t end, const string& replacement);

string string_trimLeft(const string& s);

string string_trimRight(const string& s);

string string_padLeft(const string& s, int64_t width, const string& padding);

string string_padRight(const string& s, int64_t width, const string& padding);

int64_t string_lastIndexOf(const string& s, const string& pattern, int64_t start);

int64_t string_codeUnitAt(const string& s, int64_t index);

string string_fromCharCode(int64_t code);

string string_fromCharCodes(AnyGC* list);

string int_toRadixString(int64_t value, int64_t radix);

string double_toStringAsExponential(double value, int64_t fracDigits);

string double_toStringAsFixed(double value, int64_t fracDigits);

string double_toStringAsPrecision(double value, int64_t precision);

#endif  // DART2CPP_STRING_OPS_H
