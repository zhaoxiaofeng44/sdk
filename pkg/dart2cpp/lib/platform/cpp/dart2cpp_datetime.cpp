// dart2cpp_datetime.cpp — Duration / DateTime / RegExp 实现。
// 小构造、静态工厂、getter 与 ClassInfo constexpr 初始化保持头内
// （见 dart2cpp_datetime.h）；string_toInt / string_toDouble 在 dart2cpp_string_ops.cpp。

#include "dart2cpp_lowered.h"

// ── Duration ClassInfo dispatch ──

AnyGC* Duration::_vptr_toString(AnyGC* self) {
    auto* dur = static_cast<Duration*>(self);
    int64_t totalUs = dur->inMicroseconds;
    bool negative = totalUs < 0;
    if (negative) totalUs = -totalUs;
    int64_t h = totalUs / 3600000000LL;
    int64_t rem = totalUs % 3600000000LL;
    int64_t m = rem / 60000000LL;
    rem %= 60000000LL;
    int64_t s = rem / 1000000LL;
    int64_t us = rem % 1000000LL;
    std::ostringstream oss;
    if (negative) oss << "-";
    oss << h << ":"
        << std::setfill('0') << std::setw(2) << m << ":"
        << std::setfill('0') << std::setw(2) << s << "."
        << std::setfill('0') << std::setw(6) << us;
    return _box(oss.str());
}
AnyGC* Duration::_vptr_runtimeType(AnyGC* self) {
    return _box(string("Duration"));
}
bool Duration::_vptr_eq(AnyGC* self, AnyGC* other) {
    return static_cast<Duration*>(self)->inMicroseconds == static_cast<Duration*>(other)->inMicroseconds;
}
int64_t Duration::_vptr_hashCode(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds;
}
int64_t Duration::_vptr_inDays(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds / 86400000000LL;
}
int64_t Duration::_vptr_inHours(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds / 3600000000LL;
}
int64_t Duration::_vptr_inMinutes(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds / 60000000LL;
}
int64_t Duration::_vptr_inSeconds(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds / 1000000;
}
int64_t Duration::_vptr_inMilliseconds(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds / 1000;
}
int64_t Duration::_vptr_inMicroseconds(AnyGC* self) {
    return static_cast<Duration*>(self)->inMicroseconds;
}

// ── DateTime ──

DateTime::DateTime(int64_t year, int64_t month, int64_t day,
                   int64_t hour, int64_t minute, int64_t second,
                   int64_t millisecond, int64_t microsecond, bool utc)
    : _isUtc(utc) {
    AnyGC::_classInfo = &_classInfo;
    struct tm t = {};
    t.tm_year = static_cast<int>(year - 1900);
    t.tm_mon = static_cast<int>(month - 1);
    t.tm_mday = static_cast<int>(day);
    t.tm_hour = static_cast<int>(hour);
    t.tm_min = static_cast<int>(minute);
    t.tm_sec = static_cast<int>(second);
    _epochUs = PlatformTime::civilToEpochSeconds(t, utc) * 1000000 + millisecond * 1000 + microsecond;
}

AnyGC* DateTime::_vptr_toString(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    if (!t) return _box(string("Invalid Date"));
    char buf[40];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d.%03lld",
             t->tm_year + 1900, t->tm_mon + 1, t->tm_mday,
             t->tm_hour, t->tm_min, t->tm_sec,
             static_cast<long long>((dt->_epochUs / 1000) % 1000));
    return _box(string(buf));
}
AnyGC* DateTime::_vptr_runtimeType(AnyGC* self) {
    return _box(string("DateTime"));
}
bool DateTime::_vptr_eq(AnyGC* self, AnyGC* other) {
    auto* a = static_cast<DateTime*>(self);
    auto* b = static_cast<DateTime*>(other);
    return a->_epochUs == b->_epochUs && a->_isUtc == b->_isUtc;
}
int64_t DateTime::_vptr_hashCode(AnyGC* self) {
    return static_cast<DateTime*>(self)->_epochUs;
}
int64_t DateTime::_vptr_year(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_year + 1900 : 0;
}
int64_t DateTime::_vptr_month(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_mon + 1 : 0;
}
int64_t DateTime::_vptr_day(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_mday : 0;
}
int64_t DateTime::_vptr_hour(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_hour : 0;
}
int64_t DateTime::_vptr_minute(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_min : 0;
}
int64_t DateTime::_vptr_second(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    return t ? t->tm_sec : 0;
}
int64_t DateTime::_vptr_millisecond(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    return (dt->_epochUs / 1000) % 1000;
}
int64_t DateTime::_vptr_weekday(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    if (!t) return 0;
    return t->tm_wday == 0 ? 7 : t->tm_wday;
}
int64_t DateTime::_vptr_millisecondsSinceEpoch(AnyGC* self) {
    return static_cast<DateTime*>(self)->_epochUs / 1000;
}
int64_t DateTime::_vptr_microsecondsSinceEpoch(AnyGC* self) {
    return static_cast<DateTime*>(self)->_epochUs;
}
bool DateTime::_vptr_isUtc(AnyGC* self) {
    return static_cast<DateTime*>(self)->_isUtc;
}
AnyGC* DateTime::_vptr_toIso8601String(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    const struct tm* t = dt->getTm();
    if (!t) return _box(string("Invalid Date"));
    char buf[40];
    snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02d.%03lld%s",
             t->tm_year + 1900, t->tm_mon + 1, t->tm_mday,
             t->tm_hour, t->tm_min, t->tm_sec,
             static_cast<long long>((dt->_epochUs / 1000) % 1000),
             dt->_isUtc ? "Z" : "");
    return _box(string(buf));
}
int64_t DateTime::_vptr_microsecond(AnyGC* self) {
    return static_cast<DateTime*>(self)->_epochUs % 1000;
}
AnyGC* DateTime::_vptr_add(AnyGC* self, AnyGC* duration) {
    auto* dt = static_cast<DateTime*>(self);
    auto* dur = static_cast<Duration*>(duration);
    return GC::allocateLocal(new DateTime(dt->_epochUs + dur->inMicroseconds, dt->_isUtc, _MicrosecondsTag{}));
}
AnyGC* DateTime::_vptr_subtract(AnyGC* self, AnyGC* duration) {
    auto* dt = static_cast<DateTime*>(self);
    auto* dur = static_cast<Duration*>(duration);
    return GC::allocateLocal(new DateTime(dt->_epochUs - dur->inMicroseconds, dt->_isUtc, _MicrosecondsTag{}));
}
AnyGC* DateTime::_vptr_difference(AnyGC* self, AnyGC* other) {
    auto* dt = static_cast<DateTime*>(self);
    auto* odt = static_cast<DateTime*>(other);
    return GC::allocateLocal(new Duration(dt->_epochUs - odt->_epochUs));
}
bool DateTime::_vptr_isBefore(AnyGC* self, AnyGC* other) {
    return static_cast<DateTime*>(self)->_epochUs < static_cast<DateTime*>(other)->_epochUs;
}
bool DateTime::_vptr_isAfter(AnyGC* self, AnyGC* other) {
    return static_cast<DateTime*>(self)->_epochUs > static_cast<DateTime*>(other)->_epochUs;
}
bool DateTime::_vptr_isAtSameMomentAs(AnyGC* self, AnyGC* other) {
    return static_cast<DateTime*>(self)->_epochUs == static_cast<DateTime*>(other)->_epochUs;
}
AnyGC* DateTime::_vptr_toUtc(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    return GC::allocateLocal(new DateTime(dt->_epochUs, true, _MicrosecondsTag{}));
}
AnyGC* DateTime::_vptr_toLocal(AnyGC* self) {
    auto* dt = static_cast<DateTime*>(self);
    return GC::allocateLocal(new DateTime(dt->_epochUs, false, _MicrosecondsTag{}));
}

// ── RegExpMatch ──

AnyGC* RegExpMatch::_vptr_toString(AnyGC* self) {
    return _box(static_cast<RegExpMatch*>(self)->fullMatch);
}
AnyGC* RegExpMatch::_vptr_runtimeType(AnyGC*) {
    return _box(string("RegExpMatch"));
}

string _toStr(const RegExpMatch& v) {
    return v.toString();
}

// ── RegExp ──

RegExp::RegExp(const string& source,
               bool multiLine, bool caseSensitive,
               bool unicode, bool dotAll)
    : pattern(source), _isMultiLine(multiLine),
      _isCaseSensitive(caseSensitive), _isUnicode(unicode), _isDotAll(dotAll) {
    AnyGC::_classInfo = &_classInfo;
    if (unicode) {
        throw DartUnsupportedError("RegExp unicode flag is not supported in C++ runtime");
    }
    if (dotAll) {
        throw DartUnsupportedError("RegExp dotAll flag is not supported in C++ runtime");
    }
    auto flags = std::regex::ECMAScript;
    if (multiLine) flags |= std::regex::multiline;
    if (!caseSensitive) flags |= std::regex::icase;
    _regex = std::regex(source.c_str(), flags);
}

bool RegExp::hasMatch(const string& input) const {
    try { return std::regex_search(input.cbegin(), input.cend(), _regex); }
    catch (...) { return false; }
}

RegExpMatch* RegExp::firstMatch(const string& input) const {
    std::cmatch m;
    if (std::regex_search(input.cbegin(), input.cend(), m, _regex)) {
        auto* result = GC::allocateLocal(new RegExpMatch());
        auto mf = m[0].str();
        result->fullMatch = string(mf.data(), mf.size());
        result->startPos = static_cast<int>(m.position(0));
        result->endPos = result->startPos + static_cast<int>(m.length(0));
        for (size_t i = 1; i < m.size(); i++) {
            if (m[i].matched) {
                auto g = m[i].str();
                result->groups.push_back(string(g.data(), g.size()));
            } else {
                result->groups.push_back(string(""));
            }
        }
        return result;
    }
    return nullptr;
}

List<RegExpMatch*>* RegExp::allMatches(const string& str, int start) const {
    auto* result = new List<RegExpMatch*>();
    if (start < 0) start = 0;
    if (start >= static_cast<int>(str.length())) return GC::allocateLocal(result);
    string s = str.substr(start);
    std::cmatch m;
    string::const_iterator searchStart = s.cbegin();
    int offset = start;
    while (searchStart != s.cend() && std::regex_search(searchStart, s.cend(), m, _regex)) {
        auto* match = GC::allocateLocal(new RegExpMatch());
        { auto mf = m[0].str(); match->fullMatch = string(mf.data(), mf.size()); }
        match->startPos = static_cast<int>(m[0].first - s.cbegin()) + offset;
        match->endPos = match->startPos + static_cast<int>(m.length(0));
        for (size_t i = 1; i < m.size(); i++) {
            if (m[i].matched) { auto g = m[i].str(); match->groups.push_back(string(g.data(), g.size())); }
            else match->groups.push_back(string(""));
        }
        result->_data->_storage.push_back(match);
        if (m[0].second == searchStart) {
            ++searchStart;
            offset++;
        } else {
            searchStart = m[0].second;
            offset = start + static_cast<int>(searchStart - s.cbegin());
        }
    }
    return GC::allocateLocal(result);
}

RegExpMatch* RegExp::matchAsPrefix(const string& str, int startPos) const {
    if (startPos < 0 || startPos >= static_cast<int>(str.length())) return nullptr;
    std::cmatch m;
    auto begin = str.cbegin() + startPos;
    auto end = str.cend();
    if (std::regex_search(begin, end, m, _regex, std::regex_constants::match_continuous)) {
        auto* result = GC::allocateLocal(new RegExpMatch());
        { auto mf = m[0].str(); result->fullMatch = string(mf.data(), mf.size()); }
        result->startPos = startPos;
        result->endPos = startPos + static_cast<int>(m.length(0));
        for (size_t i = 1; i < m.size(); i++) {
            if (m[i].matched) { auto g = m[i].str(); result->groups.push_back(string(g.data(), g.size())); }
            else result->groups.push_back(string(""));
        }
        return result;
    }
    return nullptr;
}

string RegExp::escape(const string& text) {
    string result;
    for (char c : text) {
        if (string("\\.^$|?*+()[]{}").find(c) != string::npos) {
            result += '\\';
        }
        result += c;
    }
    return result;
}

string RegExp::toString() const { return "RegExp(" + pattern + ")"; }

AnyGC* RegExp::_vptr_toString(AnyGC* self) {
    return _box(static_cast<RegExp*>(self)->toString());
}
AnyGC* RegExp::_vptr_runtimeType(AnyGC*) { return _box(string("RegExp")); }
bool RegExp::_vptr_eq(AnyGC* self, AnyGC* other) {
    auto* a = static_cast<RegExp*>(self);
    auto* b = static_cast<RegExp*>(other);
    return a->pattern == b->pattern && a->_isMultiLine == b->_isMultiLine &&
           a->_isCaseSensitive == b->_isCaseSensitive;
}
int64_t RegExp::_vptr_hashCode(AnyGC* self) {
    return static_cast<int64_t>(std::hash<string>{}(static_cast<RegExp*>(self)->pattern));
}
AnyGC* RegExp::_vptr_get_pattern(AnyGC* self) {
    return _box(static_cast<RegExp*>(self)->pattern);
}
bool RegExp::_vptr_hasMatch(AnyGC* self, AnyGC* input) {
    return static_cast<RegExp*>(self)->hasMatch(dynAs<string>(input));
}
AnyGC* RegExp::_vptr_firstMatch(AnyGC* self, AnyGC* input) {
    return static_cast<AnyGC*>(static_cast<RegExp*>(self)->firstMatch(dynAs<string>(input)));
}
AnyGC* RegExp::_vptr_allMatches(AnyGC* self, AnyGC* input) {
    return static_cast<AnyGC*>(static_cast<RegExp*>(self)->allMatches(dynAs<string>(input)));
}
AnyGC* RegExp::_vptr_matchAsPrefix(AnyGC* self, AnyGC* input) {
    return static_cast<AnyGC*>(static_cast<RegExp*>(self)->matchAsPrefix(dynAs<string>(input)));
}

// ── string_replaceAll / string_split — RegExp 重载（正则语义） ──

string string_replaceAll(const string& s, RegExp* re, const string& to) {
    if (!re) return s;
    try {
        std::string out = std::regex_replace(std::string(s.cbegin(), s.cend()), re->_regex,
                                             std::string(to.cbegin(), to.cend()));
        return string(out.data(), out.size());
    } catch (...) { return s; }
}

List<string>* string_split(const string& s, RegExp* re) {
    auto* result = new List<string>();
    if (!re) { result->_data->_storage.push_back(s); return GC::allocateLocal(result); }
    try {
        std::string str(s.cbegin(), s.cend());
        std::sregex_token_iterator it(str.begin(), str.end(), re->_regex, -1);
        std::sregex_token_iterator end;
        for (; it != end; ++it) {
            auto part = it->str();
            result->_data->_storage.push_back(string(part.data(), part.size()));
        }
    } catch (...) {
        result->_data->_storage.push_back(s);
    }
    return GC::allocateLocal(result);
}
