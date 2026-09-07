// dart2cpp_string_ops.cpp — _toStr / string_* 辅助函数实现。
// dart_is / dart_isNull / dart_str / _toStr<T*> / _toStr(MapEntry) 模板保持头内 inline
// （见 dart2cpp_string_ops.h）；string_toInt / string_toDouble 声明在 dart2cpp_gc.h。

#include "dart2cpp_lowered.h"

// ── _toStr 非模板重载 ──

string _toStr(int64_t v) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%lld", static_cast<long long>(v));
    return string(buf);
}
string _toStr(int v) {
    char buf[24];
    snprintf(buf, sizeof(buf), "%d", v);
    return string(buf);
}
string _toStr(double v) {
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
string _toStr(bool v) { return v ? "true" : "false"; }
string _toStr(const string& v) { return v; }
string _toStr(const char* v) { return v ? v : "null"; }
string _toStr(const std::string& v) { return string(v.data(), v.size()); }
string _toStr(AnyGC* v) {
    if (!v) return "null";
    if (v->_classInfo && v->_classInfo->toString) {
        return dynAs<string>(v->_classInfo->toString(v));
    }
    if (v->_classInfo && v->_classInfo->typeName && v->_classInfo->typeName[0])
        return _ciTypeNameStr(v->_classInfo);
    return "Instance";
}
string _toStr(TypeFunction* v) { return v ? "[TypeFunction]" : "null"; }
string _toStr(const DartException& e) { return e.toString(); }
string _toStr(std::nullptr_t) { return "null"; }
string _toStr(const ReachabilityError& v) { return v.toStringValue(); }

// ── string_* 方法辅助 ──

string string_toUpper(const string& s) {
    size_t n = s.size();
    char* buf = new char[n + 1];
    for (size_t i = 0; i < n; i++)
        buf[i] = static_cast<char>(toupper(static_cast<unsigned char>(s[i])));
    buf[n] = '\0';
    string result(buf, n);
    delete[] buf;
    return result;
}

string string_toLower(const string& s) {
    size_t n = s.size();
    char* buf = new char[n + 1];
    for (size_t i = 0; i < n; i++)
        buf[i] = static_cast<char>(tolower(static_cast<unsigned char>(s[i])));
    buf[n] = '\0';
    string result(buf, n);
    delete[] buf;
    return result;
}

string string_trim(const string& s) {
    size_t start = s.find_first_not_of(" \t\n\r\f\v");
    if (start == string::npos) return "";
    size_t end = s.find_last_not_of(" \t\n\r\f\v");
    return s.substr(start, end - start + 1);
}

List<string>* string_split(const string& s, const string& delimiter) {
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

string string_replaceAll(const string& s, const string& from, const string& to) {
    if (from.empty()) return s;
    string result = s;
    size_t start_pos = 0;
    while ((start_pos = result.find(from, start_pos)) != string::npos) {
        result.replace(start_pos, from.length(), to);
        start_pos += to.length();
    }
    return result;
}

string string_replaceFirst(const string& s, const string& from, const string& to, int64_t start) {
    if (from.empty()) return s;
    if (start < 0) start = 0;
    size_t pos = s.find(from, static_cast<size_t>(start));
    if (pos == string::npos) return s;
    string result = s;
    result.replace(pos, from.length(), to);
    return result;
}

string string_replaceRange(const string& s, int64_t start, int64_t end, const string& replacement) {
    int64_t len = static_cast<int64_t>(s.size());
    if (start < 0) start = 0;
    if (end < start) end = start;
    if (end > len) end = len;
    string result = s;
    result.replace(static_cast<size_t>(start), static_cast<size_t>(end - start), replacement);
    return result;
}

string string_trimLeft(const string& s) {
    size_t start = s.find_first_not_of(" \t\n\r\f\v");
    if (start == string::npos) return "";
    return s.substr(start);
}

string string_trimRight(const string& s) {
    size_t end = s.find_last_not_of(" \t\n\r\f\v");
    if (end == string::npos) return "";
    return s.substr(0, end + 1);
}

string string_padLeft(const string& s, int64_t width, const string& padding) {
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

string string_padRight(const string& s, int64_t width, const string& padding) {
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

int64_t string_lastIndexOf(const string& s, const string& pattern, int64_t start) {
    if (pattern.empty()) return static_cast<int64_t>(s.size());
    if (start < 0) return -1;
    size_t searchEnd = static_cast<size_t>(std::min<int64_t>(start + static_cast<int64_t>(pattern.size()) - 1, static_cast<int64_t>(s.size()) - 1));
    if (searchEnd >= s.size() && !s.empty()) searchEnd = s.size() - 1;
    size_t pos = s.rfind(pattern, searchEnd);
    if (pos == string::npos) return -1;
    return static_cast<int64_t>(pos);
}

int64_t string_codeUnitAt(const string& s, int64_t index) {
    if (index < 0 || static_cast<size_t>(index) >= s.size()) {
        throw DartRangeError("Index out of range");
    }
    return static_cast<int64_t>(static_cast<uint8_t>(s[static_cast<size_t>(index)]));
}

string string_fromCharCode(int64_t code) {
    return string(1, static_cast<char>(code));
}

string string_fromCharCodes(AnyGC* list) {
    auto* l = static_cast<List<int64_t>*>(list);
    string s;
    s.reserve(l->_data->_storage.size());
    for (int64_t c : l->_data->_storage) s.push_back(static_cast<char>(c));
    return s;
}

// ── 数值格式化 ──

string int_toRadixString(int64_t value, int64_t radix) {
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

string double_toStringAsExponential(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    std::ostringstream oss;
    oss << std::scientific << std::setprecision(static_cast<int>(fracDigits)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

string double_toStringAsFixed(double value, int64_t fracDigits) {
    if (fracDigits < 0) fracDigits = 0;
    std::ostringstream oss;
    oss << std::fixed << std::setprecision(static_cast<int>(fracDigits)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

string double_toStringAsPrecision(double value, int64_t precision) {
    if (precision <= 0) precision = 1;
    std::ostringstream oss;
    oss << std::setprecision(static_cast<int>(precision)) << value;
    auto tmp = oss.str();
    return string(tmp.data(), tmp.size());
}

// ── 字符串解析（声明见 dart2cpp_gc.h，依赖 DartFormatException） ──

int64_t string_toInt(const string& s) {
    long long v = 0;
    if (sscanf(s.c_str(), "%lld", &v) == 1) return static_cast<int64_t>(v);
    throw DartFormatException(s);
}

double string_toDouble(const string& s) {
    double v = 0;
    if (sscanf(s.c_str(), "%lf", &v) == 1) return v;
    throw DartFormatException(s);
}
