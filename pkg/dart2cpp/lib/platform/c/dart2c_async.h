/* dart2c_async.h — Promise、协程调度器、泛型类型参数表。
 * 只由 dart2c.h 包含，顺序不能调。 */
typedef struct Promise {
    AnyGC base;
    int done;
    DVal value;
    int failed;
    String error;
    AnyGC* errorObj;
} Promise;

Promise* promise_new(void);
Promise* promise_resolved_impl(AnyGC* value);
void promise_complete(Promise* p, AnyGC* value);
void promise_complete_exception(Promise* p, AnyGC* error);
bool promise_is_completed(Promise* p);
bool promise_is_pending(Promise* p);
bool promise_is_error(Promise* p);
DVal promise_typed_result(Promise* p);
Promise* promise_delayed(int64_t ticks, AnyGC* computation);
void promise_add_keep_alive(Promise* p, AnyGC* keep);
Promise* promise_catch_error(Promise* source, void* callback);
Promise* _promise_then_call(AnyGC* promise, AnyGC* onValue);
AnyGC* stream_to_list_promise(AnyGC* stream);
DVal sm_await(Promise* p);

/* async 函数先返回 Promise，函数体稍后在独立栈上跑，遇到未完成的 await 挂起。 */
typedef void (*D2CAsyncThunk)(void*);
Promise* d2c_async_start(D2CAsyncThunk fn, void* arg, size_t arg_bytes);
Promise* d2c_current_promise(void);
void* d2c_alloc_args(size_t n);
void d2c_enqueue_micro(void (*fn)(void*), void* arg, size_t arg_bytes);

/* 泛型实例的类型参数名。字面量不进对象布局，避免改动字段偏移。 */
void d2c_set_type_names(AnyGC* obj, int n, const char* const* names);
const char* d2c_type_arg(AnyGC* obj, int index);
const char* d2c_type_apply(const char* raw, int n, const char* const* args);
