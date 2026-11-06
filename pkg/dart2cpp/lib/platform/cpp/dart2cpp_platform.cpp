// dart2cpp_platform.cpp — 平台抽象层实现。
// 不可跨端（OS/目标绑定）调用的唯一集中点：移植到新平台
// （Windows / WASM / 嵌入式 / 无 stdout 环境）只需替换本文件。

#include "dart2cpp_lowered.h"

// 进程内唯一输出 sink。业务库调用 setSink 后，其它业务库的 print 走同一处。
PlatformIO::Sink PlatformIO::_sink = nullptr;

// ── PlatformTime ──

int64_t PlatformTime::nowWallClockMicros() {
    return std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
}

int64_t PlatformTime::civilToEpochSeconds(const struct tm& t, bool utc) {
    struct tm copy = t;
#if defined(_WIN32)
    if (utc) return static_cast<int64_t>(_mkgmtime(&copy));
#else
    if (utc) return static_cast<int64_t>(timegm(&copy));
#endif
    return static_cast<int64_t>(mktime(&copy));
}

bool PlatformTime::breakdown(int64_t epochSeconds, bool utc, struct tm* out) {
    time_t t = static_cast<time_t>(epochSeconds);
#if defined(_WIN32)
    return utc ? gmtime_s(out, &t) == 0 : localtime_s(out, &t) == 0;
#else
    struct tm* r = utc ? gmtime_r(&t, out) : localtime_r(&t, out);
    return r != nullptr;
#endif
}

// ── PlatformIO ──

PlatformIO::Sink PlatformIO::setSink(Sink sink) {
    Sink prev = _sink;
    _sink = sink;
    return prev;
}

PlatformIO::Sink PlatformIO::sink() { return _sink; }

void PlatformIO::printLine(const char* data, size_t len) {
    if (_sink) { _sink(data, len); return; }
    if (len > 0) std::cout.write(data, static_cast<std::streamsize>(len));
    std::cout << std::endl;
}

void PlatformIO::printLine(const char* data) {
    printLine(data ? data : "(null)", data ? std::strlen(data) : 0);
}
