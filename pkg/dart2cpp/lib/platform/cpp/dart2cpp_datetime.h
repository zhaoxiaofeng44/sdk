// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_DATETIME_H
#define DART2CPP_DATETIME_H

#include "dart2cpp_collections.h"
#include "dart2cpp_platform.h"

// ============================================================================
// 12. Duration / DateTime / RegExp 包装
// ============================================================================

struct DurationClassInfo : ClassInfo {
    constexpr DurationClassInfo();
    int64_t(*get_inDays)(AnyGC*) = nullptr;
    int64_t(*get_inHours)(AnyGC*) = nullptr;
    int64_t(*get_inMinutes)(AnyGC*) = nullptr;
    int64_t(*get_inSeconds)(AnyGC*) = nullptr;
    int64_t(*get_inMilliseconds)(AnyGC*) = nullptr;
    int64_t(*get_inMicroseconds)(AnyGC*) = nullptr;
};

struct Duration : AnyGC {
    static const DurationClassInfo _classInfo;
    int64_t inMicroseconds;

    Duration(int64_t us = 0) : inMicroseconds(us) {
        AnyGC::_classInfo = &_classInfo;
    }

    Duration(int64_t days, int64_t hours, int64_t minutes, int64_t seconds,
                   int64_t milliseconds = 0, int64_t microseconds = 0)
        : inMicroseconds(
              days * 86400000000LL +
              hours * 3600000000LL +
              minutes * 60000000LL +
              seconds * 1000000LL +
              milliseconds * 1000LL +
              microseconds) {
        AnyGC::_classInfo = &_classInfo;
    }

    static Duration* milliseconds(int64_t ms) { return GC::allocateLocal(new Duration(ms * 1000)); }
    static Duration* seconds(int64_t s) { return GC::allocateLocal(new Duration(s * 1000000)); }
    static Duration* minutes(int64_t m) { return GC::allocateLocal(new Duration(m * 60000000LL)); }
    static Duration* hours(int64_t h) { return GC::allocateLocal(new Duration(h * 3600000000LL)); }
    static Duration* days(int64_t d) { return GC::allocateLocal(new Duration(d * 86400000000LL)); }

    int64_t inMilliseconds() const { return inMicroseconds / 1000; }
    int64_t inSeconds() const { return inMicroseconds / 1000000; }
    int64_t inMinutes() const { return inMicroseconds / 60000000LL; }
    int64_t inHours() const { return inMicroseconds / 3600000000LL; }
    int64_t inDays() const { return inMicroseconds / 86400000000LL; }

    // ── ClassInfo dispatch（定义见 dart2cpp_datetime.cpp）──
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC* self);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static int64_t _vptr_inDays(AnyGC* self);
    static int64_t _vptr_inHours(AnyGC* self);
    static int64_t _vptr_inMinutes(AnyGC* self);
    static int64_t _vptr_inSeconds(AnyGC* self);
    static int64_t _vptr_inMilliseconds(AnyGC* self);
    static int64_t _vptr_inMicroseconds(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

inline constexpr DurationClassInfo::DurationClassInfo() {
    typeId = dart2cpp_type_id("Duration");
    typeName = "Duration";
    destroy = &_gcDestroy<Duration>;
    gcMark = &Duration::_gcMark_impl;
    toString = &Duration::_vptr_toString;
    get_runtimeType = &Duration::_vptr_runtimeType;
    eq = &Duration::_vptr_eq;
    get_hashCode = &Duration::_vptr_hashCode;
    get_inDays = &Duration::_vptr_inDays;
    get_inHours = &Duration::_vptr_inHours;
    get_inMinutes = &Duration::_vptr_inMinutes;
    get_inSeconds = &Duration::_vptr_inSeconds;
    get_inMilliseconds = &Duration::_vptr_inMilliseconds;
    get_inMicroseconds = &Duration::_vptr_inMicroseconds;
}
inline constexpr DurationClassInfo Duration::_classInfo{};

struct DateTimeClassInfo : ClassInfo {
    constexpr DateTimeClassInfo();
    int64_t(*get_year)(AnyGC*) = nullptr;
    int64_t(*get_month)(AnyGC*) = nullptr;
    int64_t(*get_day)(AnyGC*) = nullptr;
    int64_t(*get_hour)(AnyGC*) = nullptr;
    int64_t(*get_minute)(AnyGC*) = nullptr;
    int64_t(*get_second)(AnyGC*) = nullptr;
    int64_t(*get_millisecond)(AnyGC*) = nullptr;
    int64_t(*get_weekday)(AnyGC*) = nullptr;
    int64_t(*get_millisecondsSinceEpoch)(AnyGC*) = nullptr;
    int64_t(*get_microsecondsSinceEpoch)(AnyGC*) = nullptr;
    bool(*get_isUtc)(AnyGC*) = nullptr;
    AnyGC*(*toIso8601String)(AnyGC*) = nullptr;
    int64_t(*get_microsecond)(AnyGC*) = nullptr;
    AnyGC*(*add)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*subtract)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*difference)(AnyGC*, AnyGC*) = nullptr;
    bool(*isBefore)(AnyGC*, AnyGC*) = nullptr;
    bool(*isAfter)(AnyGC*, AnyGC*) = nullptr;
    bool(*isAtSameMomentAs)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*toUtc)(AnyGC*) = nullptr;
    AnyGC*(*toLocal)(AnyGC*) = nullptr;
};

struct DateTime : AnyGC {
    static const DateTimeClassInfo _classInfo;
    int64_t _epochUs;
    bool _isUtc = false;

    // tag type to disambiguate the internal microseconds constructor from the public milliseconds one
    struct _MicrosecondsTag {};

    DateTime() : _epochUs(0), _isUtc(false) {
        AnyGC::_classInfo = &_classInfo;
    }
    DateTime(int64_t epochMs, bool utc = false) : _epochUs(epochMs * 1000), _isUtc(utc) {
        AnyGC::_classInfo = &_classInfo;
    }
    DateTime(int64_t epochUs, bool utc, _MicrosecondsTag) : _epochUs(epochUs), _isUtc(utc) {
        AnyGC::_classInfo = &_classInfo;
    }

    DateTime(int64_t year, int64_t month, int64_t day,
             int64_t hour = 0, int64_t minute = 0, int64_t second = 0,
             int64_t millisecond = 0, int64_t microsecond = 0, bool utc = false);
    // 定义见 dart2cpp_datetime.cpp

    // ── tm 缓存（_epochUs 不可变，缓存有效期为对象生命周期） ──
    mutable struct tm _cachedTm{};
    mutable bool _tmValid = false;
    const struct tm* getTm() const {
        if (!_tmValid) {
            _tmValid = PlatformTime::breakdown(_epochUs / 1000000, _isUtc, &_cachedTm);
        }
        return _tmValid ? &_cachedTm : nullptr;
    }

    // ── 静态工厂（指针语义：GC 堆分配） ──

    static DateTime* now() {
        return GC::allocateLocal(new DateTime(PlatformTime::nowWallClockMicros(), false, _MicrosecondsTag{}));
    }

    static DateTime* utc(int64_t year, int64_t month = 1, int64_t day = 1,
                              int64_t hour = 0, int64_t minute = 0, int64_t second = 0,
                              int64_t millisecond = 0, int64_t microsecond = 0) {
        return GC::allocateLocal(new DateTime(year, month, day, hour, minute, second, millisecond, microsecond, true));
    }

    static DateTime* parse(const string& formattedString) {
        struct tm t = {};
        int ms = 0;
        if (sscanf(formattedString.c_str(), "%d-%d-%dT%d:%d:%d.%d",
                   &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour, &t.tm_min, &t.tm_sec, &ms) >= 3) {
            t.tm_year -= 1900; t.tm_mon -= 1;
            return GC::allocateLocal(new DateTime(PlatformTime::civilToEpochSeconds(t, true) * 1000000 + ms * 1000, true, _MicrosecondsTag{}));
        }
        if (sscanf(formattedString.c_str(), "%d-%d-%d %d:%d:%d.%d",
                   &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour, &t.tm_min, &t.tm_sec, &ms) >= 3) {
            t.tm_year -= 1900; t.tm_mon -= 1;
            return GC::allocateLocal(new DateTime(PlatformTime::civilToEpochSeconds(t, false) * 1000000 + ms * 1000, false, _MicrosecondsTag{}));
        }
        if (sscanf(formattedString.c_str(), "%d-%d-%d",
                   &t.tm_year, &t.tm_mon, &t.tm_mday) >= 3) {
            t.tm_year -= 1900; t.tm_mon -= 1;
            return GC::allocateLocal(new DateTime(PlatformTime::civilToEpochSeconds(t, false) * 1000000, false, _MicrosecondsTag{}));
        }
        throw DartFormatException("Invalid date format: " + formattedString);
    }

    static DateTime* tryParse(const string& formattedString) {
        try { return parse(formattedString); }
        catch (...) { throw DartFormatException("Invalid date format: " + formattedString); }
    }

    static DateTime* fromMillisecondsSinceEpoch(int64_t milliseconds, bool isUtc = false) {
        return GC::allocateLocal(new DateTime(milliseconds, isUtc));
    }

    static DateTime* fromMicrosecondsSinceEpoch(int64_t microseconds, bool isUtc = false) {
        return GC::allocateLocal(new DateTime(microseconds, isUtc, _MicrosecondsTag{}));
    }

    // ── ClassInfo dispatch（定义见 dart2cpp_datetime.cpp）──
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC* self);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static int64_t _vptr_year(AnyGC* self);
    static int64_t _vptr_month(AnyGC* self);
    static int64_t _vptr_day(AnyGC* self);
    static int64_t _vptr_hour(AnyGC* self);
    static int64_t _vptr_minute(AnyGC* self);
    static int64_t _vptr_second(AnyGC* self);
    static int64_t _vptr_millisecond(AnyGC* self);
    static int64_t _vptr_weekday(AnyGC* self);
    static int64_t _vptr_millisecondsSinceEpoch(AnyGC* self);
    static int64_t _vptr_microsecondsSinceEpoch(AnyGC* self);
    static bool _vptr_isUtc(AnyGC* self);
    static AnyGC* _vptr_toIso8601String(AnyGC* self);
    static int64_t _vptr_microsecond(AnyGC* self);
    static AnyGC* _vptr_add(AnyGC* self, AnyGC* duration);
    static AnyGC* _vptr_subtract(AnyGC* self, AnyGC* duration);
    static AnyGC* _vptr_difference(AnyGC* self, AnyGC* other);
    static bool _vptr_isBefore(AnyGC* self, AnyGC* other);
    static bool _vptr_isAfter(AnyGC* self, AnyGC* other);
    static bool _vptr_isAtSameMomentAs(AnyGC* self, AnyGC* other);
    static AnyGC* _vptr_toUtc(AnyGC* self);
    static AnyGC* _vptr_toLocal(AnyGC* self);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

inline constexpr DateTimeClassInfo::DateTimeClassInfo() {
    typeId = dart2cpp_type_id("DateTime");
    typeName = "DateTime";
    destroy = &_gcDestroy<DateTime>;
    gcMark = &DateTime::_gcMark_impl;
    toString = &DateTime::_vptr_toString;
    get_runtimeType = &DateTime::_vptr_runtimeType;
    eq = &DateTime::_vptr_eq;
    get_hashCode = &DateTime::_vptr_hashCode;
    get_year = &DateTime::_vptr_year;
    get_month = &DateTime::_vptr_month;
    get_day = &DateTime::_vptr_day;
    get_hour = &DateTime::_vptr_hour;
    get_minute = &DateTime::_vptr_minute;
    get_second = &DateTime::_vptr_second;
    get_millisecond = &DateTime::_vptr_millisecond;
    get_weekday = &DateTime::_vptr_weekday;
    get_millisecondsSinceEpoch = &DateTime::_vptr_millisecondsSinceEpoch;
    get_microsecondsSinceEpoch = &DateTime::_vptr_microsecondsSinceEpoch;
    get_isUtc = &DateTime::_vptr_isUtc;
    toIso8601String = &DateTime::_vptr_toIso8601String;
    get_microsecond = &DateTime::_vptr_microsecond;
    add = &DateTime::_vptr_add;
    subtract = &DateTime::_vptr_subtract;
    difference = &DateTime::_vptr_difference;
    isBefore = &DateTime::_vptr_isBefore;
    isAfter = &DateTime::_vptr_isAfter;
    isAtSameMomentAs = &DateTime::_vptr_isAtSameMomentAs;
    toUtc = &DateTime::_vptr_toUtc;
    toLocal = &DateTime::_vptr_toLocal;
}
inline constexpr DateTimeClassInfo DateTime::_classInfo{};

struct RegExpMatch : AnyGC {
    string fullMatch;
    std::vector<string> groups;
    int startPos = 0;
    int endPos = 0;

    static void* operator new(size_t n) { return GC::allocImmovable(n); }
    static void operator delete(void* p) noexcept {
        if (p) GC::freeObject(static_cast<AnyGC*>(p));
    }

    RegExpMatch() { AnyGC::_classInfo = &_classInfo; }

    string group(int index) const {
        if (index == 0) return fullMatch;
        if (index > 0 && index <= static_cast<int>(groups.size())) return groups[index - 1];
        return "";
    }
    int groupCount() const { return static_cast<int>(groups.size()); }
    int start() const { return startPos; }
    int end() const { return endPos; }
    string toString() const { return fullMatch; }

    static const ClassInfo _classInfo;
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC*);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

inline constexpr ClassInfo RegExpMatch::_classInfo = []() constexpr {
    ClassInfo ci;
    ci.typeId = dart2cpp_type_id("RegExpMatch");
    ci.typeName = "RegExpMatch";
    ci.destroy = &_gcDestroy<RegExpMatch>;
    ci.gcMark = &RegExpMatch::_gcMark_impl;
    ci.toString = &RegExpMatch::_vptr_toString;
    ci.get_runtimeType = &RegExpMatch::_vptr_runtimeType;
    return ci;
}();

// RegExpMatch::_vptr_toString / _vptr_runtimeType（类内已声明）与 _toStr(RegExpMatch)
// 定义见 dart2cpp_datetime.cpp
string _toStr(const RegExpMatch& v);

struct RegExpClassInfo : ClassInfo {
    AnyGC*(*get_pattern)(AnyGC*) = nullptr;
    bool(*hasMatch)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*firstMatch)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*allMatches)(AnyGC*, AnyGC*) = nullptr;
    AnyGC*(*matchAsPrefix)(AnyGC*, AnyGC*) = nullptr;
    constexpr RegExpClassInfo();
};

struct RegExp : AnyGC {
    static const RegExpClassInfo _classInfo;
    string pattern;
    std::regex _regex;
    bool _isMultiLine = false;
    bool _isCaseSensitive = true;
    bool _isUnicode = false;
    bool _isDotAll = false;

    RegExp(const string& source,
           bool multiLine = false, bool caseSensitive = true,
           bool unicode = false, bool dotAll = false);
    // 定义见 dart2cpp_datetime.cpp

    bool hasMatch(const string& input) const;
    RegExpMatch* firstMatch(const string& input) const;
    List<RegExpMatch*>* allMatches(const string& str, int start = 0) const;
    RegExpMatch* matchAsPrefix(const string& str, int startPos = 0) const;

    string getPattern() const { return pattern; }
    bool getIsMultiLine() const { return _isMultiLine; }
    bool getIsCaseSensitive() const { return _isCaseSensitive; }
    bool getIsUnicode() const { return _isUnicode; }
    bool getIsDotAll() const { return _isDotAll; }

    static string escape(const string& text);
    string toString() const;

    // ── ClassInfo dispatch（定义见 dart2cpp_datetime.cpp）──
    static AnyGC* _vptr_toString(AnyGC* self);
    static AnyGC* _vptr_runtimeType(AnyGC* self);
    static bool _vptr_eq(AnyGC* self, AnyGC* other);
    static int64_t _vptr_hashCode(AnyGC* self);
    static AnyGC* _vptr_get_pattern(AnyGC* self);
    static bool _vptr_hasMatch(AnyGC* self, AnyGC* input);
    static AnyGC* _vptr_firstMatch(AnyGC* self, AnyGC* input);
    static AnyGC* _vptr_allMatches(AnyGC* self, AnyGC* input);
    static AnyGC* _vptr_matchAsPrefix(AnyGC* self, AnyGC* input);
    static void _gcMark_impl(AnyGC* self, int flag) {}
};

inline constexpr RegExpClassInfo::RegExpClassInfo() {
    typeId = dart2cpp_type_id("RegExp");
    typeName = "RegExp";
    destroy = &_gcDestroy<RegExp>;
    gcMark = &RegExp::_gcMark_impl;
    toString = &RegExp::_vptr_toString;
    get_runtimeType = &RegExp::_vptr_runtimeType;
    eq = &RegExp::_vptr_eq;
    get_hashCode = &RegExp::_vptr_hashCode;
    get_pattern = &RegExp::_vptr_get_pattern;
    hasMatch = &RegExp::_vptr_hasMatch;
    firstMatch = &RegExp::_vptr_firstMatch;
    allMatches = &RegExp::_vptr_allMatches;
    matchAsPrefix = &RegExp::_vptr_matchAsPrefix;
}
inline constexpr RegExpClassInfo RegExp::_classInfo{};

/// string_replaceAll — RegExp 重载（正则语义；定义见 dart2cpp_datetime.cpp）
string string_replaceAll(const string& s, RegExp* re, const string& to);

/// string_split — RegExp 重载（正则语义）
List<string>* string_split(const string& s, RegExp* re);

#endif  // DART2CPP_DATETIME_H
