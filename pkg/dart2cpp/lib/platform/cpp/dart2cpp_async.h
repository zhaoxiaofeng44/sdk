// dart2cpp 运行时拆分文件 — 经伞头 dart2cpp_lowered.h 使用，请勿单独包含；
// 标准库 include 由伞头统一提供。

#ifndef DART2CPP_ASYNC_H
#define DART2CPP_ASYNC_H

#include "dart2cpp_collections.h"

// ============================================================================
// 8. Promise / GlobalScheduler / sm_await — 协作式异步
// ============================================================================

// ── PromiseBase ──
// 对齐 Dart _async.dart Promise / GlobalScheduler / sm_await

// ClassInfo subclass declarations (constructor bodies defined after structs)
struct PromiseBaseClassInfo : ClassInfo {
    constexpr PromiseBaseClassInfo();
    void(*complete)(AnyGC*, AnyGC*) = nullptr;
    void(*completeError)(AnyGC*, AnyGC*) = nullptr;
    void(*setStartCallback)(AnyGC*, std::function<void()>) = nullptr;
    void(*setTickCallback)(AnyGC*, std::function<bool()>) = nullptr;
    bool(*get_isCompleted)(AnyGC*) = nullptr;
    bool(*get_isError)(AnyGC*) = nullptr;
    bool(*get_isReady)(AnyGC*) = nullptr;
    bool(*get_isPending)(AnyGC*) = nullptr;
};

struct PromiseBase : AnyGC {
    static const PromiseBaseClassInfo _classInfo;
    enum State { READY, PENDING, COMPLETED, ERROR };

    // std::function / vector 不可 memcpy，禁止进入 Cheney 半空间
    static void* operator new(size_t n) { return GC::allocImmovable(n); }
    static void operator delete(void* p) noexcept {
        if (p) GC::freeObject(static_cast<AnyGC*>(p));
    }

    State state = PENDING;
    AnyGC* result = nullptr;
    AnyGC* error = nullptr;
    std::function<void()> startCallback;
    std::function<bool()> onTick;
    std::vector<AnyGC*> keepAlive;

    PromiseBase() { AnyGC::_classInfo = &_classInfo; }

    /// 析构时从调度器自注销（定义在 GlobalScheduler 之后）——
    /// 使不可达的 pending Promise 被 GC 回收时自动解除调度器钉住（F2 修复）
    ~PromiseBase();

    void addKeepAlive(AnyGC* obj) {
        if (obj) keepAlive.push_back(obj);
    }

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* p = static_cast<PromiseBase*>(self);
        if (p->result) _gcEdge(p->result, flag);
        if (p->error) _gcEdge(p->error, flag);
        for (auto& obj : p->keepAlive) {
            _gcEdge(obj, flag);
        }
    }

    // _vptr_setStartCallback / _vptr_setTickCallback declared here, defined after GlobalScheduler
    static void _vptr_setStartCallback(AnyGC* self, std::function<void()> cb);
    static void _vptr_setTickCallback(AnyGC* self, std::function<bool()> cb);

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        auto* p = static_cast<PromiseBase*>(self);
        string s = "Promise(";
        s += (p->state == COMPLETED ? "completed" : p->state == ERROR ? "error" :
              p->state == PENDING ? "pending" : "ready");
        s += ")";
        return _box(s);
    }
    static AnyGC* _vptr_runtimeType(AnyGC* self) {
        return _box(string("Promise"));
    }
    static void _vptr_complete(AnyGC* self, AnyGC* value) {
        auto* p = static_cast<PromiseBase*>(self);
        if (p->state == COMPLETED || p->state == ERROR) {
            throw DartStateError("Promise already resolved");
        }
        p->result = value;
        p->state = COMPLETED;
    }
    static void _vptr_completeError(AnyGC* self, AnyGC* err) {
        auto* p = static_cast<PromiseBase*>(self);
        if (p->state == COMPLETED || p->state == ERROR) {
            throw DartStateError("Promise already resolved");
        }
        p->error = err;
        p->state = ERROR;
    }
    static bool _vptr_isCompleted(AnyGC* self) {
        return static_cast<PromiseBase*>(self)->state == COMPLETED;
    }
    static bool _vptr_isError(AnyGC* self) {
        return static_cast<PromiseBase*>(self)->state == ERROR;
    }
    static bool _vptr_isReady(AnyGC* self) {
        return static_cast<PromiseBase*>(self)->state == READY;
    }
    static bool _vptr_isPending(AnyGC* self) {
        return static_cast<PromiseBase*>(self)->state == PENDING;
    }
};

inline constexpr PromiseBaseClassInfo::PromiseBaseClassInfo() {
    typeId = dart2cpp_type_id("Promise");
    typeName = "Promise";
    destroy = &_gcDestroy<PromiseBase>;
    gcMark = &PromiseBase::_gcMark_impl;
    toString = &PromiseBase::_vptr_toString;
    get_runtimeType = &PromiseBase::_vptr_runtimeType;
    complete = &PromiseBase::_vptr_complete;
    completeError = &PromiseBase::_vptr_completeError;
    setStartCallback = &PromiseBase::_vptr_setStartCallback;
    setTickCallback = &PromiseBase::_vptr_setTickCallback;
    get_isCompleted = &PromiseBase::_vptr_isCompleted;
    get_isError = &PromiseBase::_vptr_isError;
    get_isReady = &PromiseBase::_vptr_isReady;
    get_isPending = &PromiseBase::_vptr_isPending;
}

inline constexpr PromiseBaseClassInfo PromiseBase::_classInfo{};

// Free helper functions for PromiseBase operations (replacing instance methods)
inline void promise_complete(PromiseBase* p, AnyGC* value) {
    if (p->state == PromiseBase::COMPLETED || p->state == PromiseBase::ERROR) {
        throw DartStateError("Promise already resolved");
    }
    p->result = value;
    p->state = PromiseBase::COMPLETED;
}
inline void promise_completeError(PromiseBase* p, AnyGC* err) {
    if (p->state == PromiseBase::COMPLETED || p->state == PromiseBase::ERROR) {
        throw DartStateError("Promise already resolved");
    }
    p->error = err;
    p->state = PromiseBase::ERROR;
}
inline void promise_completeException(PromiseBase* p, const DartException& exception) {
    GC::RootPin pin(p);
    promise_completeError(p, _box(exception));
}

// 所有 await 错误出口共用：内置异常恢复派生类型，原始 error 仍按文本兜底。
[[noreturn]] inline void promise_rethrowError(AnyGC* error) {
    if (_isInstanceOf(error, &DartExceptionBox::_classInfo)) {
        static_cast<DartExceptionBox*>(error)->value.rethrow();
    }
    throw DartException(_anyToString(error));
}

inline bool promise_isCompleted(PromiseBase* p) { return p->state == PromiseBase::COMPLETED; }
inline bool promise_isError(PromiseBase* p) { return p->state == PromiseBase::ERROR; }
inline bool promise_isReady(PromiseBase* p) { return p->state == PromiseBase::READY; }
inline bool promise_isPending(PromiseBase* p) { return p->state == PromiseBase::PENDING; }

// ── Promise<T> ──

template<typename T>
struct Promise : PromiseBase {

    // ── 静态工厂 ──

    static Promise<T>* resolved(T value) {
        auto* promise = GC::allocateLocal(new Promise<T>());
        promise_complete(promise, _box(std::move(value)));
        return promise;
    }

    static Promise<T>* value(T value) {
        return resolved(std::move(value));
    }

    static Promise<T>* rejected(AnyGC* err) {
        auto* promise = GC::allocateLocal(new Promise<T>());
        promise_completeError(promise, err);
        return promise;
    }

    // delayed / then / catchError / whenComplete — declared as free functions after GlobalScheduler
    static Promise<T>* delayed(int ticks, std::function<T()> computation);
    static Promise<T>* delayed(int ticks, TypeFunction0<T>* computation);
    static Promise<List<T>*>* waitAll(std::vector<Promise<T>*> promises);
    static Promise<T>* any(std::vector<Promise<T>*> promises);
};

template<typename T>
inline T promise_typedResult(Promise<T>* p) { return dynAs<T>(p->result); }

template<typename T>
inline void promise_completeTyped(Promise<T>* p, T value) {
    promise_complete(p, _box(std::move(value)));
}

// ── GlobalScheduler ──

// _DelayedTask — 延迟任务记录（对齐 Dart _async.dart _DelayedTask）
struct _DelayedTask {
    int targetTick;
    std::function<void()> callback;
    PromiseBase* targetPromise;  // 用于 GC 标记

    _DelayedTask(int tick, std::function<void()> cb, PromiseBase* promise = nullptr)
        : targetTick(tick), callback(std::move(cb)), targetPromise(promise) {}
};

class GlobalScheduler {
    friend class GC;
    std::vector<PromiseBase*> _activePromises;
    std::vector<_DelayedTask> _delayedTasks;
    std::vector<PromiseBase*> _readyPromises;
    bool _ticking = false;  // tick 执行中：抑制自动 GC（防止回调中 collect 悬空 activeCopy）

    GlobalScheduler() = default;

public:
    int64_t _currentTick = 0;

    static GlobalScheduler& instance() {
        return GC::scheduler();
    }

    /// tick 是否执行中（自动 GC 据此抑制触发）
    static bool ticking() { return instance()._ticking; }

    /// GC 标记：仅保护延迟任务的 targetPromise（其 lambda 持有裸指针）。
    /// active/ready Promise 不再作为 root：不可达的 pending Promise 应被
    /// 回收，回收时经 ~PromiseBase 自注销从调度器移除（F2 修复）
    void gcMark(int flag) {
        for (auto& task : _delayedTasks) {
            if (task.targetPromise) _gcEdge(task.targetPromise, flag);
        }
    }

    void registerActivePromise(PromiseBase* p) {
        _activePromises.push_back(p);
    }

    void registerDelayedTask(int ticks, std::function<void()> cb,
                             PromiseBase* targetPromise = nullptr) {
        _delayedTasks.emplace_back(_currentTick + ticks, std::move(cb), targetPromise);
    }

    void registerReadyPromise(PromiseBase* p) {
        _readyPromises.push_back(p);
    }

    /// 显式注销 Promise（遗弃场景）：从调度器移除，使其子图可被 GC 回收。
    /// 注意：注销后调度器不再驱动该 Promise，其延迟任务（如有）一并移除。
    /// 实现见 dart2cpp_async.cpp。
    void unregisterPromise(PromiseBase* p);

    /// 推进一个调度 tick：启动回调 → 到期延迟任务 → 活跃 Promise onTick。
    /// 实现见 dart2cpp_async.cpp（tick 期间抑制自动 GC）。
    void tick();

    int tickCount() const { return static_cast<int>(_currentTick); }
    int64_t currentTick() const { return _currentTick; }

    /// 检查是否有活跃的异步工作（Promise、延迟任务等）
    bool hasActiveWork() {
        return !_activePromises.empty() ||
            !_delayedTasks.empty() ||
            !_readyPromises.empty();
    }

    /// 调度器队列计数（泄漏分析用）
    void schedulerCounts(int* active, int* ready, int* delayed);

    void reset();
};

// ── GC 静态成员定义（依赖 GlobalScheduler 完整类型） ──

inline GlobalScheduler GC::_scheduler;
inline GlobalScheduler& GC::scheduler() { return _scheduler; }

// PromiseBase 析构从调度器自注销（F2 修复），实现见 dart2cpp_async.cpp。

// GC::collectMinorInternal / collectMinor / collect 实现见 dart2cpp_async.cpp。
// maybeAutoCollect 为分配热路径，保持头内 inline。

inline void GC::maybeAutoCollect() {
    if (_autoCollectThreshold <= 0 || _collecting) return;
    if (GlobalScheduler::ticking()) return;
    if (++_allocSinceCollect >= _autoCollectThreshold) {
        _allocSinceCollect = 0;
        if (_minorsSinceFull >= kFullEveryMinors) {
            collect();
        } else {
            collectMinor();
        }
    }
}

inline void GC::noteOldAlloc() {
    if (_collecting || GlobalScheduler::ticking()) return;
    if (_autoCollectThreshold > 0) {
        maybeAutoCollect();
        return;
    }
    if (++_allocSinceCollect >= kOldAllocsPerFull) {
        _allocSinceCollect = 0;
        collect();
    }
}

// ── PromiseBase 延迟实现（依赖 GlobalScheduler 完整类型，见 dart2cpp_async.cpp） ──

// PromiseBase::_vptr_setStartCallback / _vptr_setTickCallback 实现见 dart2cpp_async.cpp。

// ── Promise<T> 延迟实现（依赖 GlobalScheduler 完整类型） ──

template<typename T>
Promise<T>* Promise<T>::delayed(int ticks, std::function<T()> computation) {
    auto* promise = GC::allocateLocal(new Promise<T>());
    GlobalScheduler::instance().registerDelayedTask(ticks, [promise, computation]() {
        try {
            promise_complete(promise, _box(computation()));
        } catch (const DartException& e) {
            promise_completeException(promise, e);
        } catch (const std::exception& e) {
            promise_completeError(promise, _box(string(e.what())));
        } catch (...) {
            promise_completeError(promise, nullptr);
        }
    }, promise);
    return promise;
}

template<typename T>
Promise<T>* Promise<T>::delayed(int ticks, TypeFunction0<T>* computation) {
    auto* promise = GC::allocateLocal(new Promise<T>());
    promise->addKeepAlive(static_cast<AnyGC*>(computation));
    GlobalScheduler::instance().registerDelayedTask(ticks, [promise, computation]() {
        try {
            promise_complete(promise, computation ? computation->fnPtr(computation) : _box(T{}));
        } catch (const DartException& e) {
            promise_completeException(promise, e);
        } catch (const std::exception& e) {
            promise_completeError(promise, _box(string(e.what())));
        } catch (...) {
            promise_completeError(promise, nullptr);
        }
    }, promise);
    return promise;
}

template<typename R, typename T>
Promise<R>* promise_then(Promise<T>* self, std::function<AnyGC*(T)> onValue) {
    // 延迟分配优化：如果已完成，直接执行回调并返回结果
    if (self->state == PromiseBase::COMPLETED) {
        try {
            AnyGC* callbackResult = onValue(dynAs<T>(self->result));
            AnyGC* gcResult = callbackResult;
            PromiseBase* innerPromise = gcResult ? (_isInstanceOf(gcResult, &PromiseBase::_classInfo) ? static_cast<PromiseBase*>(gcResult) : nullptr) : nullptr;
            if (innerPromise) {
                // flatMap 场景：返回内部 Promise
                auto* nextPromise = GC::allocateLocal(new Promise<R>());
                auto* capturedInner = innerPromise;
                nextPromise->addKeepAlive(static_cast<AnyGC*>(capturedInner));  // F5：钉住内部 Promise
                nextPromise->onTick = [capturedInner, nextPromise]() -> bool {
                    if (capturedInner->state == PromiseBase::COMPLETED) {
                        promise_complete(nextPromise, capturedInner->result);
                        return true;
                    }
                    if (capturedInner->state == PromiseBase::ERROR) {
                        promise_completeError(nextPromise, capturedInner->error);
                        return true;
                    }
                    return false;
                };
                GlobalScheduler::instance().registerActivePromise(nextPromise);
                return nextPromise;
            }
            // 直接结果：创建已完成的 Promise
            auto* nextPromise = GC::allocateLocal(new Promise<R>());
            promise_complete(nextPromise, callbackResult);
            return nextPromise;
        } catch (const DartException& e) {
            auto* nextPromise = GC::allocateLocal(new Promise<R>());
            promise_completeException(nextPromise, e);
            return nextPromise;
        } catch (const std::exception& e) {
            auto* nextPromise = GC::allocateLocal(new Promise<R>());
            promise_completeError(nextPromise, _box(string(e.what())));
            return nextPromise;
        }
    }

    // 如果已错误，直接传递错误
    if (self->state == PromiseBase::ERROR) {
        auto* nextPromise = GC::allocateLocal(new Promise<R>());
        promise_completeError(nextPromise, self->error);
        return nextPromise;
    }

    // 正常场景：延迟执行
    auto* nextPromise = GC::allocateLocal(new Promise<R>());
    // F5 修复：lambda 捕获对 GC 标记不可见，用 keepAlive 显式钉住上游 Promise，
    // 防止 self 在仅被 nextPromise->onTick 引用时被 collect 回收（UAF）
    nextPromise->addKeepAlive(static_cast<AnyGC*>(self));
    nextPromise->onTick = [self, onValue, nextPromise]() -> bool {
        if (self->state == PromiseBase::COMPLETED) {
            try {
                AnyGC* callbackResult = onValue(dynAs<T>(self->result));
                AnyGC* gcResult = callbackResult;
                PromiseBase* innerPromise = gcResult ? (_isInstanceOf(gcResult, &PromiseBase::_classInfo) ? static_cast<PromiseBase*>(gcResult) : nullptr) : nullptr;
                if (innerPromise) {
                    nextPromise->addKeepAlive(static_cast<AnyGC*>(innerPromise));  // F5：钉住内部 Promise
                    nextPromise->onTick = [innerPromise, nextPromise]() -> bool {
                        if (innerPromise->state == PromiseBase::COMPLETED) {
                            promise_complete(nextPromise, innerPromise->result);
                            return true;
                        }
                        if (innerPromise->state == PromiseBase::ERROR) {
                            promise_completeError(nextPromise, innerPromise->error);
                            return true;
                        }
                        return false;
                    };
                    return false;
                }
                promise_complete(nextPromise, callbackResult);
            } catch (const DartException& e) {
                promise_completeException(nextPromise, e);
            } catch (const std::exception& e) {
                promise_completeError(nextPromise, _box(string(e.what())));
            }
            return true;
        }
        if (self->state == PromiseBase::ERROR) {
            promise_completeError(nextPromise, self->error);
            return true;
        }
        return false;
    };
    GlobalScheduler::instance().registerActivePromise(nextPromise);
    return nextPromise;
}

template<typename T>
Promise<T>* promise_catchError(Promise<T>* self, std::function<T(AnyGC*)> onError) {
    GC::RootPin pinSelf(self);
    auto* nextPromise = new Promise<T>();
    GC::RootPin pinNext(nextPromise);
    GC::allocateLocal(nextPromise);
    if (self->state == PromiseBase::COMPLETED) {
        promise_complete(nextPromise, self->result);
        return nextPromise;
    }

    // 如果已错误，执行错误处理
    if (self->state == PromiseBase::ERROR) {
        try {
            promise_complete(nextPromise, _box(onError(self->error)));
        } catch (const DartException& e) {
            promise_completeException(nextPromise, e);
        } catch (const std::exception& e) {
            promise_completeError(nextPromise, _box(string(e.what())));
        }
        return nextPromise;
    }

    // 正常场景：延迟执行
    nextPromise->addKeepAlive(static_cast<AnyGC*>(self));  // F5：钉住上游 Promise
    nextPromise->onTick = [self, onError, nextPromise]() -> bool {
        if (self->state == PromiseBase::COMPLETED) {
            promise_complete(nextPromise, self->result);
            return true;
        }
        if (self->state == PromiseBase::ERROR) {
            try {
                promise_complete(nextPromise, _box(onError(self->error)));
            } catch (const DartException& e) {
                promise_completeException(nextPromise, e);
            } catch (const std::exception& e) {
                promise_completeError(nextPromise, _box(string(e.what())));
            }
            return true;
        }
        return false;
    };
    GlobalScheduler::instance().registerActivePromise(nextPromise);
    return nextPromise;
}

template<typename T>
Promise<T>* promise_whenComplete(Promise<T>* self, std::function<void()> action) {
    GC::RootPin pinSelf(self);
    auto* nextPromise = new Promise<T>();
    GC::RootPin pinNext(nextPromise);
    GC::allocateLocal(nextPromise);
    auto complete = [self, action, nextPromise]() -> bool {
        if (self->state != PromiseBase::COMPLETED && self->state != PromiseBase::ERROR) {
            return false;
        }
        try {
            // action 成功才转发原结果；抛出的新异常必须覆盖原错误。
            action();
            if (self->state == PromiseBase::ERROR) {
                promise_completeError(nextPromise, self->error);
            } else {
                promise_complete(nextPromise, self->result);
            }
        } catch (const DartException& e) {
            promise_completeException(nextPromise, e);
        } catch (const std::exception& e) {
            promise_completeError(nextPromise, _box(string(e.what())));
        } catch (...) {
            promise_completeError(nextPromise, nullptr);
        }
        return true;
    };
    if (!complete()) {
        nextPromise->addKeepAlive(static_cast<AnyGC*>(self));
        nextPromise->onTick = std::move(complete);
        GlobalScheduler::instance().registerActivePromise(nextPromise);
    }
    return nextPromise;
}

// ── Promise<T>::waitAll — 等待所有 Promise 完成，返回结果列表 ──

template<typename T>
Promise<List<T>*>* Promise<T>::waitAll(std::vector<Promise<T>*> promises) {
    auto* resultPromise = GC::allocateLocal(new Promise<List<T>*>());
    if (promises.empty()) {
        promise_complete(resultPromise, _box(
            GC::allocateLocal(new List<T>())));
        return resultPromise;
    }

    std::vector<AnyGC*> results(promises.size(), nullptr);
    int completedCount = 0;
    auto total = promises.size();

    for (auto* p : promises) {
        resultPromise->addKeepAlive(static_cast<AnyGC*>(p));
    }

    resultPromise->onTick = [promises, resultPromise, results = std::move(results), completedCount, total]() mutable -> bool {
        for (size_t i = 0; i < promises.size(); i++) {
            auto* p = promises[i];
            if (p->state == ERROR) {
                promise_completeError(resultPromise, p->error);
                return true;
            }
            if (p->state == COMPLETED && results[i] == nullptr) {
                results[i] = p->result;
                completedCount++;
            }
        }
        if (completedCount == static_cast<int>(total)) {
            auto* list = GC::allocateLocal(new List<T>());
            for (const auto& r : results) {
                list->_data->_storage.push_back(dynAs<T>(r));
            }
            promise_complete(resultPromise, _box(list));
            return true;
        }
        return false;
    };
    GlobalScheduler::instance().registerActivePromise(resultPromise);
    return resultPromise;
}

// ── Promise<T>::any — 返回第一个完成的 Promise 的结果（竞赛语义） ──

template<typename T>
Promise<T>* Promise<T>::any(std::vector<Promise<T>*> promises) {
    auto* resultPromise = GC::allocateLocal(new Promise<T>());
    if (promises.empty()) {
        return resultPromise; // 永远 pending
    }

    for (auto* p : promises) {
        resultPromise->addKeepAlive(static_cast<AnyGC*>(p));
    }

    resultPromise->onTick = [promises, resultPromise]() -> bool {
        for (auto* p : promises) {
            if (p->state == COMPLETED) {
                promise_complete(resultPromise, p->result);
                return true;
            }
            if (p->state == ERROR) {
                promise_completeError(resultPromise, p->error);
                return true;
            }
        }
        return false;
    };
    GlobalScheduler::instance().registerActivePromise(resultPromise);
    return resultPromise;
}

// ── promise_value / promise_delayed / promise_then — lowered 函数包装器 ──
// 这些函数对应 lowered Dart 代码中的 promise_value, promise_delayed, then 链

template<typename T>
Promise<T>* promise_value(T val) {
    return Promise<T>::resolved(val);
}

template<typename T>
Promise<T>* promise_delayed(int64_t delayTicks, TypeFunction0<T>* computation) {
    return Promise<T>::delayed(static_cast<int>(delayTicks), computation);
}

/// duration_ticks — Duration 毫秒数 → 调度 tick（1 tick = 10ms，ceil + clamp(1, 100000)）
inline int64_t duration_ticks(int64_t ms) {
    int64_t t = (ms >= 0) ? (ms + 9) / 10 : ms / 10;
    return t < 1 ? 1 : (t > 100000 ? 100000 : t);
}

// _PromiseThen<R>::call(receiver, onValue) — only R is explicit, T is deduced
// Accepts the concrete TypeFunctionN subtype so the callback argument type is known.
template<typename R>
struct _PromiseThen {
    template<typename T, typename Closure>
    static Promise<R>* call(Promise<T>* this__, Closure* onValue) {
        GC::RootPin pinSelf(this__);
        GC::RootPin pinCallback(onValue);
        // 直接返回 then 的 Promise，共用错误捕获/转发及 flatten 路径。
        auto* resultPromise = promise_then<R>(this__, std::function<AnyGC*(T)>([onValue](T val) -> AnyGC* {
            // fnPtr 为统一擦除签名：实参经 _boxElem 装箱为 AnyGC*
            return onValue->fnPtr(onValue, _boxElem(val));
        }));
        resultPromise->addKeepAlive(static_cast<AnyGC*>(onValue));
        return resultPromise;
    }
};

// ── sm_await<T> — 阻塞式 await（对齐 Dart sm_await，含递归深度计数） ──

// inline：多 TU 共享同一实体（原 static 内部链接会导致每个 TU 一份副本，
// 深度计数互相不可见）
inline int _sm_awaitDepth = 0;
inline const int _sm_awaitMaxDepth = 500;

// RAII guard for sm_await depth tracking
struct SmAwaitDepthGuard {
    SmAwaitDepthGuard() {
        _sm_awaitDepth++;
        if (_sm_awaitDepth > _sm_awaitMaxDepth) {
            _sm_awaitDepth--;
            char buf[80];
            snprintf(buf, sizeof(buf), "sm_await recursion depth exceeded %lld",
                     static_cast<long long>(_sm_awaitMaxDepth));
            throw DartStateError(string(buf));
        }
    }
    ~SmAwaitDepthGuard() {
        _sm_awaitDepth--;
    }
    // 禁用拷贝和移动
    SmAwaitDepthGuard(const SmAwaitDepthGuard&) = delete;
    SmAwaitDepthGuard& operator=(const SmAwaitDepthGuard&) = delete;
};

template<typename T>
T sm_await(PromiseBase* promise) {
    if (!promise) {
        throw DartStateError("sm_await: null promise");
    }

    // RAII guard ensures depth is always decremented, even on exceptions
    SmAwaitDepthGuard depthGuard;

    // 如果已完成，直接返回
    if (promise->state == PromiseBase::COMPLETED) return dynAs<T>(promise->result);
    if (promise->state == PromiseBase::ERROR) {
        promise_rethrowError(promise->error);
    }

    // 如果是 READY，启动回调
    if (promise->state == PromiseBase::READY && promise->startCallback) {
        promise->state = PromiseBase::PENDING;
        promise->startCallback();
        promise->startCallback = nullptr;
        if (promise->state == PromiseBase::COMPLETED) return dynAs<T>(promise->result);
        if (promise->state == PromiseBase::ERROR) {
            promise_rethrowError(promise->error);
        }
    }

    // 循环 tick 直到完成
    int maxRounds = 100000;
    int rounds = 0;
    while (promise->state != PromiseBase::COMPLETED && promise->state != PromiseBase::ERROR && rounds < maxRounds) {
        GlobalScheduler::instance().tick();
        rounds++;
    }

    if (rounds >= maxRounds) {
        char buf[80];
        snprintf(buf, sizeof(buf), "sm_await: deadlock detected after %lld ticks",
                 static_cast<long long>(maxRounds));
        throw DartStateError(string(buf));
    }

    if (promise->state == PromiseBase::ERROR) {
        promise_rethrowError(promise->error);
    }

    if constexpr (std::is_same_v<T, AnyGC*>) {
        return promise->result;
    } else {
        return dynAs<T>(promise->result);
    }
}

// ── sm_await passthrough for non-Promise values ──
template<typename T>
inline T sm_await(T value) {
    return value;
}

// ── sm_await(AnyGC*) overloads — 从 AnyGC* 中提取 PromiseBase* ──
template<typename T>
inline T sm_await(AnyGC* promiseValue) {
    PromiseBase* promise = promiseValue ? (_isInstanceOf(promiseValue, &PromiseBase::_classInfo) ? static_cast<PromiseBase*>(promiseValue) : nullptr) : nullptr;
    if (!promise) {
        if constexpr (std::is_same_v<T, AnyGC*>) {
            return promiseValue;
        } else {
            return dynAs<T>(promiseValue);
        }
    }
    return sm_await<T>(promise);
}

// Overload for AnyGC* passthrough
inline AnyGC* sm_await(AnyGC* value) {
    return value;
}

// ── AsyncStateMachine<T> ──

template<typename T>
struct AsyncStateMachineClassInfo : ClassInfo {
    bool(*step)(AnyGC*) = nullptr;
    AnyGC*(*start)(AnyGC*) = nullptr;
    void(*completeWith)(AnyGC*, AnyGC*) = nullptr;
    void(*completeWithError)(AnyGC*, AnyGC*) = nullptr;
};

template<typename T>
struct AsyncStateMachine : AnyGC {
    static const AsyncStateMachineClassInfo<T> _baseClassInfo;
    int smState = 0;
    Promise<T>* promise;
    const AsyncStateMachineClassInfo<T>* _classInfo = nullptr;

    // start 回调捕获 this，不可整理移动
    static void* operator new(size_t n) { return GC::allocImmovable(n); }
    static void operator delete(void* p) noexcept {
        if (p) GC::freeObject(static_cast<AnyGC*>(p));
    }

    AsyncStateMachine() {
        promise = GC::allocateLocal(new Promise<T>());
        AnyGC::_classInfo = &_baseClassInfo;
    }

    static void _gcMark_impl(AnyGC* self, int flag) {
        auto* sm = static_cast<AsyncStateMachine<T>*>(self);
        if (sm->promise) _gcEdge(sm->promise, flag);
    }

    // ── ClassInfo dispatch ──
    static AnyGC* _vptr_toString(AnyGC* self) {
        return _box(string("AsyncStateMachine"));
    }
    static AnyGC* _vptr_runtimeType(AnyGC* self) {
        return _box(string("AsyncStateMachine"));
    }
    static bool _vptr_step(AnyGC* self) {
        auto* sm = static_cast<AsyncStateMachine*>(self);
        auto* ci = static_cast<const AsyncStateMachineClassInfo<T>*>(sm->AnyGC::_classInfo);
        if (ci && ci->step) {
            return ci->step(sm);
        }
        return true;
    }
    static AnyGC* _vptr_start(AnyGC* self) {
        auto* sm = static_cast<AsyncStateMachine*>(self);
        sm->promise->onTick = [sm]() -> bool {
            return AsyncStateMachine::_vptr_step(sm);
        };
        sm->promise->addKeepAlive(static_cast<AnyGC*>(sm));
        GlobalScheduler::instance().registerActivePromise(sm->promise);
        return static_cast<AnyGC*>(sm->promise);
    }
    static void _vptr_completeWith(AnyGC* self, AnyGC* value) {
        auto* sm = static_cast<AsyncStateMachine*>(self);
        promise_completeTyped(sm->promise, _unboxElem<T>(value));
    }
    static void _vptr_completeWithError(AnyGC* self, AnyGC* error) {
        auto* sm = static_cast<AsyncStateMachine*>(self);
        promise_completeError(sm->promise, error);
    }
};

template<typename T>
inline constexpr AsyncStateMachineClassInfo<T> AsyncStateMachine<T>::_baseClassInfo = []() constexpr {
    AsyncStateMachineClassInfo<T> ci;
    ci.typeId = dart2cpp_type_id("AsyncStateMachine");
    ci.typeName = "AsyncStateMachine";
    ci.destroy = &_gcDestroy<AsyncStateMachine<T>>;
    ci.gcMark = &AsyncStateMachine<T>::_gcMark_impl;
    ci.toString = &AsyncStateMachine<T>::_vptr_toString;
    ci.get_runtimeType = &AsyncStateMachine<T>::_vptr_runtimeType;
    ci.step = &AsyncStateMachine<T>::_vptr_step;
    ci.start = &AsyncStateMachine<T>::_vptr_start;
    ci.completeWith = &AsyncStateMachine<T>::_vptr_completeWith;
    ci.completeWithError = &AsyncStateMachine<T>::_vptr_completeWithError;
    return ci;
}();

// ── AsyncStateMachine lowered 函数包装器 ──
template<typename T> void AsyncStateMachine_completeWith(AsyncStateMachine<T>* this__, T value) {
    promise_completeTyped(this__->promise, std::move(value));
}
template<typename T> void AsyncStateMachine_completeWithError(AsyncStateMachine<T>* this__, AnyGC* error) {
    promise_completeError(this__->promise, error);
}
template<typename T> Promise<T>* AsyncStateMachine_start(AsyncStateMachine<T>* this__) {
    return static_cast<Promise<T>*>(AsyncStateMachine<T>::_vptr_start(this__));
}
template<typename T> bool AsyncStateMachine_step(AsyncStateMachine<T>* this__) {
    return AsyncStateMachine<T>::_vptr_step(this__);
}
template<typename T> AsyncStateMachine<T>* AsyncStateMachine_new(AsyncStateMachine<T>* this__) {
    this__->smState = 0;
    this__->promise = GC::allocateLocal(new Promise<T>());
    return this__;
}

#endif  // DART2CPP_ASYNC_H
