# tc (dart2cpp)

tc is a Dart-syntax language that runs only by lowering Kernel AST into procedural C. The Dart frontend is used to parse; tc programs are not executed on the Dart VM. Host bindings are `external` methods, implemented by the C runtime.

## Project Structure

```
lib/
├── dart_to_cpp.dart          # Public API re-exports
├── restorer/
│   ├── dart_restorer.dart    # Analyzer: class hierarchy, vtables, closure envs,
│   │                         # generic specialization collection
│   ├── cpp_emitter.dart      # C11 code emitter (Kernel AST visitors → C)
│   └── c_lower.dart          # Semantic/ABI normalization passes
└── platform/
    └── c/
        ├── dart2c.c          # Runtime unity translation unit
        ├── dart2c.h          # Runtime public header
        ├── build_runtime.sh  # Shared runtime build (static + shared lib)
        └── src/              # Runtime modules: platform, gc, collections,
                              # string, async, native

test/                          # Test suite (14 cases) + GC/leak verification
tool/                          # Development utilities
sample/                        # Conversion pipeline examples
```

## Core Functionality

The pipeline: Dart source → `dart compile kernel` → Kernel AST → C11 source, with special handling for:

### OOP Lowering
- Class methods become static free functions taking an explicit `this` pointer
- Virtual method dispatch via `ClassInfo` vtable (typed function pointers)
- Closure environment structs for captured variables
- Box types for mutable value captures

### Key Transformations

1. **Class Methods → Static Functions**
 ```c
 // Dart: class Dog { void speak() { print("Woof!"); } }
 void Dog_speak(DogValue* this_);
 ```

2. **Virtual Dispatch via ClassInfo**
 ```c
 // Dart: animal.speak();
 ((const AnimalClassInfo*)D2C_CI(animal))->speak(animal);
 ```

3. **Closure Environment Structs**
 - Automatically generates `ClosureEnv_N` structs for closures with captures
 - Handles variable boxing for mutable value type captures
 - Preserves reference semantics across closure boundaries

4. **Type Mapping**
 - Collections: `List` → `DList`, `Map` → `Map`, `Set` → `Set`
 - Futures: `Future<T>` → `Promise`
 - Primitives: `int` → `int64_t`, `double` → `double`, `String` → `String` wrapper
 - Generic type parameters erased to `DVal` (tagged union) + `_d2c_tn` runtime type names

5. **Async/await → State Machine Coroutines**
 - `AsyncStateMachine` structs + `Promise` + scheduler
 - Cooperative scheduling driven by `sm_await`

## Architecture Highlights

### Emitter
- Single-pass emission driven by pre-collected class metadata
  (`_ClassInfoCollector`: hierarchy, vtables, closure envs, generic specializations)
- Generic method calls are specialized at each call site; vptr keys carry type suffixes
- The emitter directly produces C11 — `c_lower.dart` only runs the few
  semantic/ABI passes that still matter (trace with `D2C_TRACE_PASSES=1`)

### Runtime (lib/platform/c/)
- Mark-and-sweep GC with root registration (`gc_allocate_global`) and
  automatic threshold-triggered collection
- Conservative stack scanning in `gc_collect`
- Exceptions via `DExFrame` setjmp/longjmp frames

## Testing

All 14 test cases pass: Kernel compile → C generation → strict C11 compilation:

```bash
dart test/run_all_restorer_tests.dart
```

Runtime verification (compile & run generated programs under ASan/UBSan,
output diffed against `test/expected`):

```bash
./test/run_all_c_tests.sh
```

GC/leak verification (exit-time residual measurement + ASan):

```bash
./test/run_gc_leak_tests.sh
```

Multi-file / multi-package emission (per-library `.c` + shared header, runtime
output diffed against `expected.out`, incremental build regression):

```bash
dart test/run_multifile_tests.dart
```

Test coverage includes:
- Basic types and operators
- Control flow and loops
- Classes, inheritance, and mixins
- Generics and type parameters
- Closures and variable capture
- Async/await state machines
- Collections and complex OOP patterns
- Multi-file / multi-package: cross-library rename disambiguation, cross-library
  inheritance & generics, `package:` libraries

## Multi-file / Multi-package Emission

`emitCppFilesFromComponent(component, outDir, {runtimeIncludeDir, programName})`
emits one `.c` per user library (local and `package:`; `dart:` stays
runtime-provided), a shared `<program>.h`, and a `build.sh`. Key mechanisms:

- **Cross-library rename disambiguation** — colliding class / top-level names are
  prefixed with the library name on the Kernel AST before collection (entry `main`
  is never renamed); no collision keeps original names.
- **Global topological class order** — superclass and interfaces precede
  implementors across all libraries.
- **Single-definition shared header** — header definitions use `static` (internal
  linkage); type identity relies on `typeId` integers, not addresses.
- **Order-independent static init** — subclass ClassInfo builds its base subobject
  by calling the base `make_*ClassInfo()` (pure) and links `inherits` to the base
  chain head address, so initialization never depends on another TU's statics.
- **Incremental build** — content-fingerprint (cksum) based rebuild in `build.sh`
  + shared `build_runtime.sh`; compiler/header/source changes trigger precise
  recompilation.

## Development Tools

- `dart tool/tc.dart <src.tc> <out_dir> [--single] [--packages=<pc>]` — compile tc to C (default: multi-file). `.tc` is staged for the Dart parser; `tool/convert_dual.dart` calls the same driver.
- `dart tool/gen_cpp.dart [test_name]` — generate C to /tmp for inspection
- `dart tool/inspect_kernel.dart <dill> <class>` — inspect Kernel AST

### Environment Variables
- `DART_SDK_BIN` — Override dart executable path (used by tools)
- `DART_SDK_ROOT` — Override SDK root for platform dill resolution
- `D2C_DUMP_PRELOWER` — Dump pre-lowering C for debugging
- `D2C_TRACE_PASSES` — Trace which c_lower passes mutate the output

## Dependencies

- `kernel`: Dart Kernel AST (via local path override)
- `_fe_analyzer_shared`: Frontend analyzer shared components (via local path override)
