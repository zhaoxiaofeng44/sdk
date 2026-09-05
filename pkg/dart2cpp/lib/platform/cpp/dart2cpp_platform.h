// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_PLATFORM_H
#define DART2CPP_PLATFORM_H


// ============================================================================
// P. 平台抽象层 — 不可跨端（OS/目标绑定）调用的集中点（仅静态方法）
// ============================================================================
// 约定：运行时与生成代码不得直接触碰平台能力（stdout 写出、civil 时间
// ⇄ epoch 换算、本地时区分解、墙钟时钟源等），一律经本节静态方法转发。
// 移植到新目标（Windows / WASM / 嵌入式 / 无 stdout 环境）时，
// 只需替换本节实现，其余代码与生成代码零改动。

/// 平台时间能力
struct PlatformTime {
    /// 当前墙钟时间（Unix epoch 微秒）
    static int64_t nowWallClockMicros() {
        return std::chrono::duration_cast<std::chrono::microseconds>(
            std::chrono::system_clock::now().time_since_epoch()).count();
    }

    /// civil 时间（struct tm 字段布局）→ epoch 秒。
    /// utc=true 走 UTC 换算；false 按本地时区。
    /// 平台点：POSIX timegm()（Windows 为 _mkgmtime()）/ C 标准 mktime()。
    /// mktime 可能就地规范化入参，故对副本操作，语义与直接调用一致。
    static int64_t civilToEpochSeconds(const struct tm& t, bool utc) {
        struct tm copy = t;
#if defined(_WIN32)
        if (utc) return static_cast<int64_t>(_mkgmtime(&copy));
#else
        if (utc) return static_cast<int64_t>(timegm(&copy));
#endif
        return static_cast<int64_t>(mktime(&copy));
    }

    /// epoch 秒 → civil 时间分解（写入 out）。
    /// utc=true 用 UTC，false 用本地时区。成功返回 true。
    /// 平台点：优先可重入的 POSIX gmtime_r/localtime_r
    /// （Windows 为 gmtime_s/localtime_s），避免静态缓冲的线程不安全版本。
    static bool breakdown(int64_t epochSeconds, bool utc, struct tm* out) {
        time_t t = static_cast<time_t>(epochSeconds);
#if defined(_WIN32)
        return utc ? gmtime_s(out, &t) == 0 : localtime_s(out, &t) == 0;
#else
        struct tm* r = utc ? gmtime_r(&t, out) : localtime_r(&t, out);
        return r != nullptr;
#endif
    }
};

/// 平台输出能力（Dart print 的唯一落地通道）
struct PlatformIO {
    /// 输出落地函数：接收一行内容（不含换行符），由实现自行决定去向
    using Sink = void(*)(const char* data, size_t len);

private:
    inline static Sink _sink = nullptr;  // null → 默认 stdout

public:
    /// 替换输出落地（无 stdout 的目标平台在此挂接）；返回前一个 sink
    static Sink setSink(Sink sink) {
        Sink prev = _sink;
        _sink = sink;
        return prev;
    }
    static Sink sink() { return _sink; }

    /// 写一行：默认路径追加 '\n' 并刷新（对齐原 std::endl 语义）
    static void printLine(const char* data, size_t len) {
        if (_sink) { _sink(data, len); return; }
        if (len > 0) std::cout.write(data, static_cast<std::streamsize>(len));
        std::cout << std::endl;
    }
    /// 写一行（C 字符串，长度按 strlen；null 以 "(null)" 兜底）
    static void printLine(const char* data) {
        printLine(data ? data : "(null)", data ? std::strlen(data) : 0);
    }
};

#endif  // DART2CPP_PLATFORM_H
