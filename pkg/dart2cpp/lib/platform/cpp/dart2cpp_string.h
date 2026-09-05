// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_STRING_H
#define DART2CPP_STRING_H

// ============================================================================
// 0. string / StringPool — 两层字符串体系
// ============================================================================
// 第一层 StringPool：全局字符串池，hashmap（hash → 桶）存储 char* 及
//   相关信息（长度、hash、引用计数），内容相同的字符串共享同一池条目。
// 第二层 string：值语义句柄，持有一个池条目指针；拷贝/移动/析构
//   管理条目的引用计数，当没有任何 string 持有某条目时（计数归零），
//   该条目从池中移除并释放内存。
// 变更操作（+= / push_back / replace 等）采用"生成新内容 → 重新入池"
//   策略，池内条目始终不可变，保证共享安全。

class string;

class StringPool {
public:
    struct Entry {
        char* data = nullptr;      // NUL 结尾的字符数组（池拥有）
        size_t length = 0;
        size_t hash = 0;
        int64_t refCount = 0;      // 持有该条目的 string 数量
    };

private:
    std::unordered_map<size_t, std::vector<Entry*>> _buckets;

    StringPool() = default;

    static size_t _hashContent(const char* data, size_t len) {
        // FNV-1a
        size_t h = static_cast<size_t>(1469598103934665603ULL);
        for (size_t i = 0; i < len; i++) {
            h ^= static_cast<unsigned char>(data[i]);
            h *= static_cast<size_t>(1099511628211ULL);
        }
        return h;
    }

public:
    /// 计算内容 hash（供调用方先算 hash 再走 acquireOwn 免拷贝路径）
    static size_t hashContent(const char* data, size_t len) { return _hashContent(data, len); }

    StringPool(const StringPool&) = delete;
    StringPool& operator=(const StringPool&) = delete;

    ~StringPool() {
        // 清理仍被泄漏句柄持有的条目（如未回收的 GC 对象），避免退出时泄漏
        for (auto& kv : _buckets) {
            for (Entry* e : kv.second) {
                delete[] e->data;
                delete e;
            }
        }
        _buckets.clear();
    }

    static StringPool& instance() {
        static StringPool pool;
        return pool;
    }

    /// 从池中获取（或创建）内容为 [data, data+len) 的条目，引用计数 +1
    Entry* acquire(const char* data, size_t len) {
        size_t h = _hashContent(data, len);
        std::vector<Entry*>& bucket = _buckets[h];
        for (size_t i = 0; i < bucket.size(); i++) {
            Entry* e = bucket[i];
            if (e->length == len && (len == 0 || std::memcmp(e->data, data, len) == 0)) {
                e->refCount++;
                return e;
            }
        }
        Entry* e = new Entry();
        char* buf = new char[len + 1];
        if (len > 0) std::memcpy(buf, data, len);
        buf[len] = '\0';
        e->data = buf;
        e->length = len;
        e->hash = h;
        e->refCount = 1;
        bucket.push_back(e);
        return e;
    }

    /// acquire 的零二次拷贝变体：buf 为调用方 new char[] 分配（所有权转移）。
    /// 池中已有相同内容时释放 buf 复用已有条目；未命中时直接接管 buf 入池。
    /// 行为与 acquire(data, len) 完全一致，仅免去命中场景下的重复拷贝。
    Entry* acquireOwn(char* ownedBuf, size_t len, size_t hash) {
        std::vector<Entry*>& bucket = _buckets[hash];
        for (size_t i = 0; i < bucket.size(); i++) {
            Entry* e = bucket[i];
            if (e->length == len && (len == 0 || std::memcmp(e->data, ownedBuf, len) == 0)) {
                e->refCount++;
                delete[] ownedBuf;
                return e;
            }
        }
        Entry* e = new Entry();
        e->data = ownedBuf;
        e->length = len;
        e->hash = hash;
        e->refCount = 1;
        bucket.push_back(e);
        return e;
    }


    /// 释放一个条目的引用；计数归零时从池中移除并释放内存
    void release(Entry* e) {
        if (!e) return;
        e->refCount--;
        if (e->refCount > 0) return;
        auto it = _buckets.find(e->hash);
        if (it != _buckets.end()) {
            std::vector<Entry*>& bucket = it->second;
            bucket.erase(std::remove(bucket.begin(), bucket.end(), e), bucket.end());
            if (bucket.empty()) _buckets.erase(it);
        }
        delete[] e->data;
        delete e;
    }
};

/// string — 引用计数式字符串句柄（内容存储于 StringPool）
class string {
public:
    static constexpr size_t npos = static_cast<size_t>(-1);
    using const_iterator = const char*;

private:
    StringPool::Entry* _entry;

    std::string_view _view() const {
        return _entry ? std::string_view(_entry->data, _entry->length) : std::string_view();
    }

    /// 释放当前条目并绑定到内容 [data, data+len) 的池条目
    void _reassign(const char* data, size_t len) {
        StringPool& pool = StringPool::instance();
        StringPool::Entry* next = pool.acquire(data, len);
        if (_entry) pool.release(_entry);
        _entry = next;
    }

    /// _reassign 的零二次拷贝变体：buf 为调用方 new char[] 分配（所有权转移）
    void _reassignOwn(char* buf, size_t len, size_t hash) {
        StringPool& pool = StringPool::instance();
        StringPool::Entry* next = pool.acquireOwn(buf, len, hash);
        if (_entry) pool.release(_entry);
        _entry = next;
    }

public:
    string() : _entry(StringPool::instance().acquire("", 0)) {}
    string(const char* s)
        : _entry(StringPool::instance().acquire(s ? s : "", s ? std::strlen(s) : 0)) {}
    string(const char* s, size_t len)
        : _entry(StringPool::instance().acquire(s ? s : "", s ? len : 0)) {}
    string(std::string_view sv)
        : _entry(StringPool::instance().acquire(sv.data(), sv.size())) {}
    string(size_t count, char c) : _entry(nullptr) {
        char* buf = new char[count + 1];
        if (count > 0) std::memset(buf, static_cast<unsigned char>(c), count);
        buf[count] = '\0';
        StringPool& pool = StringPool::instance();
        _entry = pool.acquireOwn(buf, count, pool.hashContent(buf, count));
    }
    string(const string& other) : _entry(other._entry) {
        if (_entry) _entry->refCount++;
    }
    string(string&& other) noexcept : _entry(other._entry) {
        // 源句柄重置为空串条目，保持析构安全
        other._entry = StringPool::instance().acquire("", 0);
    }
    ~string() {
        if (_entry) StringPool::instance().release(_entry);
    }

    string& operator=(const string& other) {
        if (this != &other) {
            StringPool::Entry* next = other._entry;
            if (next) next->refCount++;
            if (_entry) StringPool::instance().release(_entry);
            _entry = next;
        }
        return *this;
    }
    string& operator=(string&& other) noexcept {
        if (this != &other) {
            if (_entry) StringPool::instance().release(_entry);
            _entry = other._entry;
            other._entry = StringPool::instance().acquire("", 0);
        }
        return *this;
    }
    string& operator=(const char* s) {
        _reassign(s ? s : "", s ? std::strlen(s) : 0);
        return *this;
    }

    // ── 访问 ──
    const char* c_str() const { return _entry ? _entry->data : ""; }
    const char* data() const { return c_str(); }
    size_t size() const { return _entry ? _entry->length : 0; }
    size_t length() const { return size(); }
    bool empty() const { return size() == 0; }
    char operator[](int64_t i) const { return c_str()[i]; }
    char at(size_t i) const {
        if (i >= size()) throw std::out_of_range("string::at");
        return c_str()[i];
    }
    const char* begin() const { return c_str(); }
    const char* end() const { return c_str() + size(); }
    const char* cbegin() const { return c_str(); }
    const char* cend() const { return c_str() + size(); }

    /// 池条目指针（相同内容共享同一条目，可用于快速相等判断）
    size_t hashValue() const { return _entry ? _entry->hash : 0; }

    // ── 比较 ──
    int compare(const string& other) const { return _view().compare(other._view()); }
    int compare(const char* other) const { return _view().compare(other ? other : ""); }
    bool operator==(const string& other) const {
        if (_entry == other._entry) return true;
        return size() == other.size() && std::memcmp(c_str(), other.c_str(), size()) == 0;
    }
    bool operator!=(const string& other) const { return !(*this == other); }
    bool operator==(const char* other) const {
        return _view() == std::string_view(other ? other : "");
    }
    bool operator!=(const char* other) const { return !(*this == other); }
    bool operator<(const string& other) const { return _view() < other._view(); }

    // ── 拼接（生成新内容并重新入池；acquireOwn 免二次拷贝） ──
    string& operator+=(const string& other) {
        if (other.empty()) return *this;
        size_t newLen = size() + other.size();
        char* buf = new char[newLen + 1];
        std::memcpy(buf, c_str(), size());
        std::memcpy(buf + size(), other.c_str(), other.size());
        buf[newLen] = '\0';
        _reassignOwn(buf, newLen, StringPool::hashContent(buf, newLen));
        return *this;
    }
    string& operator+=(const char* s) {
        if (!s || !*s) return *this;
        size_t slen = std::strlen(s);
        size_t newLen = size() + slen;
        char* buf = new char[newLen + 1];
        std::memcpy(buf, c_str(), size());
        std::memcpy(buf + size(), s, slen);
        buf[newLen] = '\0';
        _reassignOwn(buf, newLen, StringPool::hashContent(buf, newLen));
        return *this;
    }
    string& operator+=(char c) {
        size_t newLen = size() + 1;
        char* buf = new char[newLen + 1];
        std::memcpy(buf, c_str(), size());
        buf[size()] = c;
        buf[newLen] = '\0';
        _reassignOwn(buf, newLen, StringPool::hashContent(buf, newLen));
        return *this;
    }

    // ── 变更操作 ──
    void reserve(size_t) {}  // 池化存储无需预留容量（兼容接口）
    void push_back(char c) { *this += c; }
    string& replace(size_t pos, size_t count, const string& str) {
        size_t curLen = size();
        if (pos > curLen) pos = curLen;
        if (count > curLen - pos) count = curLen - pos;
        size_t newLen = curLen - count + str.size();
        char* buf = new char[newLen + 1];
        std::memcpy(buf, c_str(), pos);
        std::memcpy(buf + pos, str.c_str(), str.size());
        std::memcpy(buf + pos + str.size(), c_str() + pos + count, curLen - pos - count);
        buf[newLen] = '\0';
        _reassignOwn(buf, newLen, StringPool::hashContent(buf, newLen));
        return *this;
    }

    // ── 子串与查找 ──
    string substr(size_t pos = 0, size_t count = npos) const {
        std::string_view v = _view();
        if (pos > v.size()) pos = v.size();
        return string(v.substr(pos, count));
    }
    size_t find(const string& sub, size_t pos = 0) const { return _view().find(sub._view(), pos); }
    size_t find(const char* s, size_t pos = 0) const { return _view().find(s ? s : "", pos); }
    size_t find(char c, size_t pos = 0) const { return _view().find(c, pos); }
    size_t rfind(const string& sub, size_t pos = npos) const { return _view().rfind(sub._view(), pos); }
    size_t rfind(char c, size_t pos = npos) const { return _view().rfind(c, pos); }
    size_t find_first_of(const char* s, size_t pos = 0) const { return _view().find_first_of(s ? s : "", pos); }
    size_t find_first_not_of(const char* s, size_t pos = 0) const { return _view().find_first_not_of(s ? s : "", pos); }
    size_t find_last_not_of(const char* s, size_t pos = npos) const { return _view().find_last_not_of(s ? s : "", pos); }
};

inline string operator+(string lhs, const string& rhs) { lhs += rhs; return lhs; }
inline string operator+(string lhs, const char* rhs) { lhs += rhs; return lhs; }
inline string operator+(string lhs, char rhs) { lhs += rhs; return lhs; }
inline string operator+(const char* lhs, const string& rhs) {
    string result(lhs);
    result += rhs;
    return result;
}
inline string operator+(char lhs, const string& rhs) {
    string result;
    result += lhs;
    result += rhs;
    return result;
}
inline bool operator==(const char* lhs, const string& rhs) { return rhs == lhs; }
inline bool operator!=(const char* lhs, const string& rhs) { return !(rhs == lhs); }

inline std::ostream& operator<<(std::ostream& os, const string& s) {
    if (s.size() > 0) os.write(s.data(), static_cast<std::streamsize>(s.size()));
    return os;
}

// ── std::hash 特化 — 使 ::string（Dart String）可作 unordered_map/set 的键 ──
namespace std {
template<>
struct hash<::string> {
    size_t operator()(const ::string& s) const { return s.hashValue(); }
};
}  // namespace std

// Forward declarations for template functions used in collection templates
template<typename... Args>
string dart_str(Args&&... args);

// Forward declarations needed by AnyGC (defined later)
struct AnyGC;
struct ClassInfo;
class GlobalScheduler;
template<typename T> T dynAs(AnyGC* obj);

#endif  // DART2CPP_STRING_H
