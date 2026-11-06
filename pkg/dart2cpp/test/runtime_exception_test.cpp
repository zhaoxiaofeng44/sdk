#include "dart2cpp_lowered.h"
#include <cstdio>
#include <stdexcept>

static void check(bool value) {
    if (!value) throw std::runtime_error("runtime exception regression");
}

static void catchErrorCollection(bool pending) {
    auto* source = new Promise<int64_t>();
    GC::RootPin sourcePin(source);
    GC::allocateLocal(source);
    if (!pending) promise_completeException(source, DartStateError("source"));
    auto* recovered = promise_catchError<int64_t>(source,
        std::function<int64_t(AnyGC*)>([](AnyGC* error) {
            GC::RootPin errorPin(error);
            GC::collect();
            check(dart_is<DartExceptionBox>(error));
            check(static_cast<DartExceptionBox*>(error)->value.kind == DartException::Kind::StateError);
            return int64_t{41};
        }));
    GC::RootPin recoveredPin(recovered);
    if (pending) promise_completeException(source, DartStateError("source"));
    check(sm_await<int64_t>(_box(recovered)) == 41);
}

int main() {
    GC::setAutoCollectThreshold(0);
    catchErrorCollection(false);
    catchErrorCollection(true);
    for (auto kind : {DartException::Kind::Exception, DartException::Kind::StateError,
            DartException::Kind::ArgumentError, DartException::Kind::RangeError,
            DartException::Kind::FormatException, DartException::Kind::UnsupportedError,
            DartException::Kind::UnimplementedError}) {
        auto* source = GC::allocateLocal(new Promise<int64_t>());
        GC::RootPin sourcePin(source);
        promise_completeException(source, DartException("roundtrip", kind));
        bool caught = false;
        try {
            sm_await<int64_t>(_box(source));
        } catch (const DartException& error) {
            caught = error.kind == kind && error.message == string("roundtrip");
        }
        check(caught);
    }
    {
        auto* source = GC::allocateLocal(new Promise<int64_t>());
        GC::RootPin sourcePin(source);
        promise_completeException(source, DartStateError("old"));
        auto* completed = promise_whenComplete<int64_t>(source, [] {
            GC::collect();
            throw DartArgumentError("new");
        });
        GC::RootPin completedPin(completed);
        check(completed->keepAlive.empty());
        bool caught = false;
        try {
            sm_await<int64_t>(_box(completed));
        } catch (const DartArgumentError& error) {
            caught = error.message == string("new");
        }
        check(caught);
    }
    GC::setAutoCollectThreshold(1);
    catchErrorCollection(false);
    catchErrorCollection(true);
    GC::setAutoCollectThreshold(0);
    GC::collect();
    std::puts("PASS: runtime exception and callback GC checks");
}
