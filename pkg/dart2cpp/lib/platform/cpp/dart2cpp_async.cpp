// dart2cpp_async.cpp — 异步调度冷路径实现。
// 分配热路径（maybeAutoCollect）与全部模板（Promise<T> / sm_await /
// AsyncStateMachine<T>）保持头内 inline（见 dart2cpp_async.h）；
// 本文件承载依赖 GlobalScheduler 完整类型的调度器与 collect 实现。

#include "dart2cpp_lowered.h"

// 进程内唯一调度器。与 GC 堆一起放在运行库，供全部业务库共用。
GlobalScheduler GC::_scheduler;

// ── PromiseBase 析构：从调度器自注销（F2 修复） ──

PromiseBase::~PromiseBase() {
    GlobalScheduler::instance().unregisterPromise(this);
}

// ── GlobalScheduler 冷路径 ──

void GlobalScheduler::unregisterPromise(PromiseBase* p) {
    _activePromises.erase(
        std::remove(_activePromises.begin(), _activePromises.end(), p),
        _activePromises.end());
    _readyPromises.erase(
        std::remove(_readyPromises.begin(), _readyPromises.end(), p),
        _readyPromises.end());
    _delayedTasks.erase(
        std::remove_if(_delayedTasks.begin(), _delayedTasks.end(),
            [p](const _DelayedTask& t) { return t.targetPromise == p; }),
        _delayedTasks.end());
}

void GlobalScheduler::tick() {
    // RAII 守卫：tick 期间抑制自动 GC —— 若回调中触发 collect，
    // activeCopy 中可能出现已回收的 Promise（悬空）
    struct TickGuard {
        bool& flag;
        explicit TickGuard(bool& f) : flag(f) { flag = true; }
        ~TickGuard() { flag = false; }
    } guard(_ticking);

    _currentTick++;

    // 第一阶段：触发所有 ready 状态的 Promise 的启动回调
    auto readyCopy = _readyPromises;
    _readyPromises.clear();
    for (auto* p : readyCopy) {
        if (p->state == PromiseBase::READY && p->startCallback) {
            p->state = PromiseBase::PENDING;
            p->startCallback();
            p->startCallback = nullptr;
        }
    }

    // 第二阶段：触发到期的延迟任务
    for (auto it = _delayedTasks.begin(); it != _delayedTasks.end(); ) {
        if (it->targetTick <= _currentTick) {
            it->callback();
            it = _delayedTasks.erase(it);
        } else {
            ++it;
        }
    }

    // 第三阶段：驱动所有活跃 Promise
    auto activeCopy = _activePromises;
    _activePromises.clear();
    for (auto* p : activeCopy) {
        if (p->state == PromiseBase::COMPLETED || p->state == PromiseBase::ERROR) continue;
        if (p->onTick) {
            p->onTick();
        }
        if (p->state != PromiseBase::COMPLETED && p->state != PromiseBase::ERROR) {
            _activePromises.push_back(p);
        }
    }
}

void GlobalScheduler::schedulerCounts(int* active, int* ready, int* delayed) {
    if (active) *active = static_cast<int>(_activePromises.size());
    if (ready) *ready = static_cast<int>(_readyPromises.size());
    if (delayed) *delayed = static_cast<int>(_delayedTasks.size());
}

void GlobalScheduler::reset() {
    _activePromises.clear();
    _delayedTasks.clear();
    _readyPromises.clear();
    _currentTick = 0;
}

// ── GC::collectMinor / collect（依赖 GlobalScheduler）──

/// Minor：Cheney 拷贝 nursery。老对象整表当根扫字段（无写屏障）。
int GC::collectMinorInternal() {
    if (!_space[0]) ensureSpaces(configuredSemiSize());
    if (_configuredSemiSize > _spaceCapacity) {
        growSemispaces(_configuredSemiSize);
    }

    uint8_t* fromBegin = _space[_fromSpace];
    uint8_t* fromEnd = _bump;
    if (!fromBegin || fromBegin >= fromEnd) {
        return 0;
    }

    // 不在这里按「已满」预扩容：满园 nursery 正是 Minor 回收短命对象的时机。
    // 仅当上次 evacuate 请求了更大半空间时才扩。

    int toIdx = 1 - _fromSpace;
    _toBump = _space[toIdx];
    _scan = _toBump;
    _copyFromBegin = fromBegin;
    _copyFromEnd = fromEnd;
    _gcVisitMode = kVisitCopy;
    _minorNurseryCopies = 0;
    _markQueue.clear();
    int flag = _currentFlag;

    copyScanPreciseRoots();
    _scheduler.gcMark(flag);
    // Minor（无写屏障）：扫描全部老对象字段里的 nursery 指针。
    // 全局根也在 _objects 里，不必再单独扫一遍 _roots。
    for (size_t i = 0; i < _objects.size(); i++) {
        AnyGC* obj = _objects[i];
        if (!inCopyFromSpace(obj)) {
            visitFields(obj, flag);
        }
    }
    cheneyDrain(flag);

    int dead = 0;
    for (uint8_t* p = fromBegin; p + sizeof(GcHeader) <= fromEnd; ) {
        auto* h = reinterpret_cast<GcHeader*>(p);
        size_t total = alignUp(sizeof(GcHeader) + h->size);
        if (total == 0 || p + total > fromEnd) break;
        if (!(h->flags & GC_HDR_FORWARDED)) {
            AnyGC* obj = reinterpret_cast<AnyGC*>(h + 1);
            dead++;
            _gcFree(obj);
        }
        p += total;
    }

    _fromSpace = toIdx;
    _bump = _toBump;
    _toBump = nullptr;
    _scan = nullptr;
    _copyFromBegin = nullptr;
    _copyFromEnd = nullptr;
    _gcVisitMode = kVisitMark;

    rebuildAfterMinor(fromBegin, fromEnd);

    size_t used = nurseryUsed();
    size_t want = _configuredSemiSize ? _configuredSemiSize : _spaceCapacity;
    if (used * 2 > _spaceCapacity) {
        want = std::max(want, _spaceCapacity * 2);
    }
    if (want > _spaceCapacity) {
        growSemispaces(want);
    }

    _minorsSinceFull++;
    return dead;
}

int GC::collectMinor() {
    struct CollectGuard {
        bool& flag;
        explicit CollectGuard(bool& f) : flag(f) { flag = true; }
        ~CollectGuard() { flag = false; }
    } guard(_collecting);
    _allocSinceCollect = 0;
    return collectMinorInternal();
}

int GC::collect() {
    struct CollectGuard {
        bool& flag;
        explicit CollectGuard(bool& f) : flag(f) { flag = true; }
        ~CollectGuard() { flag = false; }
    } guard(_collecting);
    _allocSinceCollect = 0;
    _gcVisitMode = kVisitMark;
    _markQueue.clear();

    _currentFlag++;
    int flag = _currentFlag;

    // Full：标记 → 疏散存活 nursery（含未注册对象）→ fixup → 清死对象
    markPreciseRoots(flag);
    _scheduler.gcMark(flag);
    for (size_t i = 0; i < _roots.size(); i++) {
        _gcMark(_roots[i], flag);
    }

    int deadNursery = 0;
    int deadOld = 0;

    if (!_space[0]) ensureSpaces(configuredSemiSize());
    if (_configuredSemiSize > _spaceCapacity) {
        growSemispaces(_configuredSemiSize);
    }

    uint8_t* fromBegin = _space[_fromSpace];
    uint8_t* fromEnd = _bump;
    int toIdx = 1 - _fromSpace;
    _toBump = _space[toIdx];
    _scan = _toBump;

    // 疏散：先扫 nursery 半空间（未进 _objects 的小对象），再扫老对象表
    if (fromBegin && fromBegin < fromEnd) {
        for (uint8_t* p = fromBegin; p + sizeof(GcHeader) <= fromEnd; ) {
            auto* h = reinterpret_cast<GcHeader*>(p);
            size_t total = alignUp(sizeof(GcHeader) + h->size);
            if (total == 0 || p + total > fromEnd) break;
            AnyGC* obj = reinterpret_cast<AnyGC*>(h + 1);
            if (obj->gcFlag == flag) evacuate(obj);
            p += total;
        }
    }
    for (size_t i = 0; i < _objects.size(); i++) {
        AnyGC* obj = _objects[i];
        if (obj->gcFlag == flag) evacuate(obj);
    }

    _gcVisitMode = kVisitFixup;
    for (size_t i = 0; i < _roots.size(); i++) {
        _roots[i] = mapForward(_roots[i]);
    }
    fixupPreciseRoots();
    {
        std::unordered_set<AnyGC*> visited;
        // fixup 老对象字段
        for (size_t i = 0; i < _objects.size(); i++) {
            AnyGC* old = _objects[i];
            if (old->gcFlag != flag) continue;
            AnyGC* live = mapForward(old);
            if (!visited.insert(live).second) continue;
            if (live->_classInfo && live->_classInfo->gcMark) {
                live->_classInfo->gcMark(live, flag);
            }
        }
        // fixup 已拷贝到 to-space 的 nursery 字段
        for (uint8_t* p = _space[toIdx]; p < _toBump; ) {
            auto* h = reinterpret_cast<GcHeader*>(p);
            size_t total = alignUp(sizeof(GcHeader) + h->size);
            if (total == 0 || p + total > _toBump) break;
            AnyGC* live = reinterpret_cast<AnyGC*>(h + 1);
            if (visited.insert(live).second && live->_classInfo && live->_classInfo->gcMark) {
                live->_classInfo->gcMark(live, flag);
            }
            p += total;
        }
    }
    _gcVisitMode = kVisitMark;

    std::vector<AnyGC*> toDelete;
    for (size_t i = 0; i < _objects.size(); i++) {
        if (_objects[i]->gcFlag != flag) toDelete.push_back(_objects[i]);
    }
    // 只保留标记存活的老对象
    {
        std::vector<AnyGC*> survivors;
        survivors.reserve(_objects.size());
        std::unordered_set<AnyGC*> seen;
        for (size_t i = 0; i < _objects.size(); i++) {
            AnyGC* old = _objects[i];
            if (old->gcFlag != flag) continue;
            AnyGC* live = mapForward(old);
            if (seen.insert(live).second) survivors.push_back(live);
        }
        _objects.swap(survivors);
        _registered.clear();
        for (AnyGC* o : _objects) _registered.insert(o);
        for (size_t i = 0; i < _roots.size(); i++) {
            _roots[i] = mapForward(_roots[i]);
        }
        _roots.erase(
            std::remove_if(_roots.begin(), _roots.end(),
                [flag](AnyGC* obj) { return !obj || obj->gcFlag != flag; }),
            _roots.end());
    }

    // 销毁未转发 nursery + 未标记老对象
    if (fromBegin && fromBegin < fromEnd) {
        for (uint8_t* p = fromBegin; p + sizeof(GcHeader) <= fromEnd; ) {
            auto* h = reinterpret_cast<GcHeader*>(p);
            size_t total = alignUp(sizeof(GcHeader) + h->size);
            if (total == 0 || p + total > fromEnd) break;
            if (!(h->flags & GC_HDR_FORWARDED)) {
                deadNursery++;
                _gcFree(reinterpret_cast<AnyGC*>(h + 1));
            }
            p += total;
        }
    }

    _fromSpace = toIdx;
    _bump = _toBump;
    _toBump = nullptr;
    _scan = nullptr;
    _nurseryCount = countNurseryObjects();

    deadOld = static_cast<int>(toDelete.size());
    for (size_t i = 0; i < toDelete.size(); i++) {
        _gcFree(toDelete[i]);
    }

    size_t used = nurseryUsed();
    size_t want = _configuredSemiSize ? _configuredSemiSize : _spaceCapacity;
    if (used * 2 > _spaceCapacity) {
        want = std::max(want, _spaceCapacity * 2);
    }
    if (want > _spaceCapacity) {
        growSemispaces(want);
    }

    _minorsSinceFull = 0;
    return deadNursery + deadOld;
}

// ── PromiseBase 延迟实现 ──

void PromiseBase::_vptr_setStartCallback(AnyGC* self, std::function<void()> cb) {
    auto* p = static_cast<PromiseBase*>(self);
    p->startCallback = std::move(cb);
    GC::allocateLocal(p);
    p->state = READY;
    GlobalScheduler::instance().registerReadyPromise(p);
}

void PromiseBase::_vptr_setTickCallback(AnyGC* self, std::function<bool()> cb) {
    auto* p = static_cast<PromiseBase*>(self);
    p->onTick = std::move(cb);
    GC::allocateLocal(p);
    GlobalScheduler::instance().registerActivePromise(p);
}
