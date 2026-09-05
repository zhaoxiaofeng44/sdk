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

// _toStr 重载集（必须在 dart_str 模板之前声明）
inline string _toStr(int64_t v) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(v));
    return string(buf);
}
inline string _toStr(int v) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%d", v);
    return string(buf);
}
inline string _toStr(double v) {
    std::ostringstream oss;
    oss << v;
    auto tmp = oss.str();
    string s(tmp.data(), tmp.size());
    if (s.find('.') == string::npos && s.find('e') == string::npos &&
        s.find('i') == string::npos && s.find('n') == string::npos) {
        s += ".0";
    }
    return s;
}
inline string _toStr(bool v) { return v ? "true" : "false"; }
inline string _toStr(const string& v) { return v; }
inline string _toStr(const char* v) { return v ? v : "null"; }
inline string _toStr(const std::string& v) { return string(v.data(), v.size()); }
inline string _toStr(AnyGC* v) {
    if (!v) return "null";
    if (v->_classInfo && v->_classInfo->toString) {
        return dynAs<string>(v->_classInfo->toString(v));
    }
    if (v->_classInfo && v->_classInfo->typeName && v->_classInfo->typeName[0])
        return _ciTypeNameStr(v->_classInfo);
    return "Instance";
}
inline string _toStr(TypeFunction* v) { return v ? "[TypeFunction]" : "null"; }
inline string _toStr(const DartException& e) { return e.toString(); }
inline string _toStr(std::nullptr_t) { return "null"; }
inline string _toStr(const ReachabilityError& v) { return v.toStringValue(); }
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

/// string_toUpper — 转换为大写
inline string string_toUpper(const string& s) {
    size_t n = s.size();
    char* buf = new char[n + 1];
    for (size_t i = 0; i < n; i++)
        buf[i] = static_cast<char>(toupper(static_cast<unsigned char>(s[i])));
    buf[n] = '\0';
    string result(buf, n);
    delete[] buf;
    return result;
}

/// string_toLower — 转换为小写
inline string string_toLower(const string& s) {
    size_t n = s.size();
    char* buf = new char[n + 1];
    for (size_t i = 0; i < n; i++)
        buf[i] = static_cast<char>(tolower(static_cast<unsigned char>(s[i])));
    buf[n] = '\0';
    string result(buf, n);
    delete[] buf;
    return result;
}

/// string_trim — 去除首尾空白
inline string string_trim(const string& s) {
    size_t start = s.find_first_not_of(" \t\n\r\f\v");
    if (start == string::npos) return "";
    size_t end = s.find_last_not_of(" \t\n\r\f\v");
    return s.substr(start, end - start + 1);
}

/// string_split — 分割字符串
inline List<string>* string_split(const string& s, const string& delimiter) {
    auto* result = new List<string>();
    if (delimiter.empty()) {
        // Split into individual characters
        for (char c : s) {
            result->_data->_storage.push_back(string(1, c));
        }
    } else {
        size_t start = 0;
        size_t end = s.find(delimiter);
        while (end != string::npos) {
            result->_data->_storage.push_back(s.substr(start, end - start));
            start = end + delimiter.length();
            end = s.find(delimiter, start);
        }
        result->_data->_storage.push_back(s.substr(start));
    }
    return GC::allocateLocal(result);
}

/// string_replaceAll — 替换所有匹配
inline string string_replaceAll(const string& s, const string& from, const string& to) {
    if (from.empty()) return s;
    string result = s;
    size_t start_pos = 0;
    while ((start_pos = result.find(from, start_pos)) != string::npos) {
        result.replace(start_pos, from.length(), to);
        start_pos += to.length();
    }
    return result;
}

/// string_replaceFirst — 替换首个匹配（可选起始位置）
inline string string_replaceFirst(const string& s, const string& from, const string& to, int64_t start) {
    if (from.empty()) return s;
    if (start < 0) start = 0;
    size_t pos = s.find(from, static_cast<size_t>(start));
    if (pos == string::npos) return s;
    string result = s;
    result.replace(pos, from.length(), to);
    return result;
}

/// string_replaceRange — 替换 [start, end) 区间
inline string string_replaceRange(const string& s, int64_t start, int64_t end, const string& replacement) {
    int64_t len = static_cast<int64_t>(s.size());
    if (start < 0) start = 0;
    if (end < start) end = start;
    if (end > len) end = len;
    string result = s;
    result.replace(static_cast<size_t>(start), static_cast<size_t>(end - start), replacement);
    return result;
}

/// string_trimLeft — 去除左侧空白
inline string string_trimLeft(const string& s) {
    size_t start = s.find_first_not_of(" \t\n\r\f\v");
    if (start == string::npos) return "";
    return s.substr(start);
}

/// string_trimRight — 去除右侧空白
inline string string_trimRight(const string& s) {
    size_t end = s.find_last_not_of(" \t\n\r\f\v");
    if (end == string::npos) return "";
    return s.substr(0, end + 1);
}

/// string_padLeft — 左侧填充至指定宽度
inline string string_padLeft(const string& s, int64_t width, const string& padding) {
    if (width <= static_cast<int64_t>(s.size())) return s;
    string pad = padding.empty() ? string(" ") : padding;
    int64_t missing = width - static_cast<int64_t>(s.size());
    string prefix;
    if (pad.size() == 1) {
        prefix = string(static_cast<size_t>(missing), pad[0]);
    } else {
        int64_t reps = missing / static_cast<int64_t>(pad.size());
        int64_t remainder = missing % static_cast<int64_t>(pad.size());
        for (int64_t i = 0; i < reps; ++i) prefix += pad;
        prefix += pad.substr(0, static_cast<size_t>(remainder));
    }
    return prefix + s;
}

/// string_padRight — 右侧填充至指定宽度
inline string string_padRight(const string& s, int64_t width, const string& padding) {
    if (width <= static_cast<int64_t>(s.size())) return s;
    string pad = padding.empty() ? string(" ") : padding;
    int64_t missing = width - static_cast<int64_t>(s.size());
    string suffix;
    if (pad.size() == 1) {
        suffix = string(static_cast<size_t>(missing), pad[0]);
    } else {
        int64_t reps = missing / static_cast<int64_t>(pad.size());
        int64_t remainder = missing % static_cast<int64_t>(pad.size());
        for (int64_t i = 0; i < reps; ++i) suffix += pad;
        suffix += pad.substr(0, static_cast<size_t>(remainder));
    }
    return s + suffix;
}

/// string_lastIndexOf — 从右侧查找子串（可选起始位置）
inline int64_t string_lastIndexOf(const string& s, const string& pattern, int64_t start) {
    if (pattern.empty()) return static_cast<int64_t>(s.size());
    if (start < 0) return -1;
    size_t searchEnd = static_cast<size_t>(std::min<int64_t>(start + static_cast<int64_t>(pattern.size()) - 1, static_cast<int64_t>(s.size()) - 1));
    if (searchEnd >= s.size() && !s.empty()) searchEnd = s.size() - 1;
    size_t pos = s.rfind(pattern, searchEnd);
    if (pos == string::npos) return -1;
    return static_cast<int64_t>(pos);
}

/// string_codeUnitAt — 返回指定位置字符的码元
inline int64_t string_codeUnitAt(const string& s, int64_t index) {
    if (index < 0 || static_cast<size_t>(index) >= s.size()) {
        throw DartRangeError("Index out of range");
    }
    return static_cast<int64_t>(static_cast<uint8_t>(s[static_cast<size_t>(index)]));
}

/// string_fromCharCode — 将单个码元转为单字符字符串
inline string string_fromCharCode(int64_t code) {
    return string(1, static_cast<char>(code));
}

/// string_fromCharCodes — 将码元列表（List<int64_t>）转为字符串
inline string string_fromCharCodes(AnyGC* list) {
    auto* l = static_cast<List<int64_t>*>(list);
    string s;
    s.reserve(l->_data->_storage.size());
    for (int64_t c : l->_data->_storage) s.push_back(static_cast<char>(c));
    return s;
}

/// int_toRadixString — 将整数按指定进制转换为字符串（radix 2-36）
inline string int_toRadixString(int64_t value, int64_t radix) {
    if (radix < 2 || radix > 36) {
        throw DartUnsupportedError("Radix out of range");
    }
    if (value == 0) return "0";
    const char* digits = "0123456789abcdefghijklmnopqrstuvwxyz";
    bool negative = value < 0;
    uint64_t u = negative ? static_cast<uint64_t>(-(value + 1)) + 1 : static_cast<uint64_t>(value);
    char buf[65];
    int idx = 0;
    while (u > 0) {
        buf[idx++] = digits[u % static_cast<uint64_t>(radix)];
        u /= static_cast<uint64_t>(radix);
    }
    if (negative) buf[idx++] = '-';
    for (int i = 0; i < idx / 2; i++) {
        char tmp = buf[i];
        buf[i] = buf[idx - 1 - i];
        buf[idx - 1 - i] = tmp;
    }
    buf[idx] = '\0';
    return string(buf, static_cast<size_t>(idx));
}

/// double_toStringAsExponential — 双精度浮点数科学计数法字符串
inline string double_toStringAsExponential(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    std::ostringstream oss;
    oss << std::scientific << std::setprecision(static_cast<int>(fracDigits)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

/// double_toStringAsFixed — 定点小数（替代生成代码中的 ostringstream IIFE）
inline string double_toStringAsFixed(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    std::ostringstream oss;
    oss << std::fixed << std::setprecision(static_cast<int>(fracDigits)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

/// double_toStringAsPrecision — 指定有效位数
inline string double_toStringAsPrecision(double value, int64_t precision) {
    if (precision <= 0) precision = 1;
    std::ostringstream oss;
    oss << std::setprecision(static_cast<int>(precision)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

#endif  // DART2CPP_STRING_OPS_H
