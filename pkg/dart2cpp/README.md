# dart2cpp

A Dart-to-C++ compiler that transforms Dart source code into lowered C++ via Kernel AST.

## Overview

The pipeline compiles Dart source to Kernel AST, then emits C++ with OOP lowering transformations:

- Classes → `XValue` structs + static functions
- Virtual dispatch → `ClassInfo` vtable (typed function pointers)
- Closures → environment classes with captured variable boxing
- Async/await → state machine coroutines (`Promise` + `GlobalScheduler`)
- Memory → mark-and-sweep GC (`AnyGC` base + `GC::collect`)

## Quick Start

### Prerequisites

- Dart SDK ≥ 3.0.0
- C++17 compiler (clang++ / g++)

### Run Tests

```bash
dart test/run_all_restorer_tests.dart   # Kernel compile → C++ generate → C++ compile
./run_all_cpp_tests.sh                  # Compile & run generated C++ programs
dart test/run_multifile_tests.dart      # Multi-file / multi-package emission (runtime diff vs dart run)
./test/run_wasm_tests.sh                # Compile & run generated C++ as WebAssembly (em++ → wasm3)
```

Multi-file test artifacts are built and executed under
`.dart_tool/dart2cpp_tests/` in this project.

### WebAssembly Target

The same generated C++ runs unchanged as WebAssembly, executed by an
embedded [wasm3](https://github.com/wasm3/wasm3) host — no node/JS glue
involved (Dart → C++ → wasm → wasm3):

```bash
brew install emscripten      # prerequisite (em++ on PATH)
./test/run_wasm_tests.sh     # em++ → standalone .wasm → wasm3 host; output diffed against the native baseline
```

- The wasm3 interpreter is vendored under `third_party/wasm3/` and built on
  demand; the host (`tool/wasm3_host.c`) provides the WASI shim
- C++ exceptions use the final wasm EH encoding (`-fwasm-exceptions
  -sWASM_LEGACY_EXCEPTIONS=0` = tags + try_table; requires a wasm3 build with
  EH support, i.e. master ≥ 2026-08 — brew 0.9.0 does not include it)
- Standalone WASI output (`-sSTANDALONE_WASM=1`), GC heap grows on demand
  (`-sALLOW_MEMORY_GROWTH`)
- The seven runtime `.cpp` files compile for wasm without modification
- The vendored wasm3 includes a fix preventing exited `try_table` handlers
  from being reactivated during unwinding; nested and deferred C++ exceptions
  are covered by a standalone regression test

### Convert a Dart File

```bash
dart tool/convert_dual.dart <source.dart> <output_dir>
```

By default this emits **multiple C++ files** — one `.cpp` per Dart library the
entry imports (local files and `package:` libraries), plus a shared header and a
build script. The script archives those sources into a business library and
links the shared runtime:

```
<output_dir>/
├── <program>.h        # shared declarations (all libraries)
├── <program>.cpp      # entry library (contains main)
├── <lib>.cpp          # one per imported library
├── lib<program>.a     # business library (produced by build.sh)
├── <program>          # executable linked against the shared runtime
└── build.sh           # incremental compile & link (.o cache in .dart2cpp)
```

The runtime is a separate library. `build_runtime.sh` builds it once beside
the headers; every business `build.sh` that uses the same runtime directory
links that copy instead of compiling the runtime again:

```
lib/platform/cpp/.dart2cpp_runtime/
├── libdart2cpp_runtime.a       # static runtime (ASan, wasm, fully static)
└── libdart2cpp_runtime.dylib   # shared runtime (.so on Linux)
```

Process-wide state — the GC heap, the scheduler, the string pool, and the
print sink — has a single definition in that shared library. Additional
business libraries built with `-shared` against it see the same heap.

```bash
bash lib/platform/cpp/build_runtime.sh
bash <output_dir>/build.sh && <output_dir>/<program>
```

Options:

- `--single` — emit one combined `.cpp` (legacy layout).
- `--packages=<package_config.json>` — resolve `package:` imports.

Generated C++ includes `lib/platform/cpp/dart2cpp_lowered.h`. Link the runtime
library; the headers alone do not contain the heap or the string pool:

```bash
clang++ -std=c++17 -I lib/platform/cpp <output>.cpp \
  lib/platform/cpp/.dart2cpp_runtime/libdart2cpp_runtime.dylib -o <output>
```

### Programmatic API

```dart
import 'package:dart2cpp/dart_to_cpp.dart';

// Single combined source string (legacy).
String cpp = emitCppFromComponent(component);

// Multi-file: one .cpp per library + shared header + build.sh.
CppEmissionResult result = emitCppFilesFromComponent(
  component,
  outDir,
  // Relative paths are resolved from the generator's working directory.
  runtimeIncludeDir: '/absolute/path/to/dart2cpp/lib/platform/cpp',
);
```

## Project Structure

```
lib/
├── dart_to_cpp.dart                    # Public API entry point
├── restorer/
│   ├── dart_restorer.dart              # Analyzer: class info collection, vtables, closures
│   └── cpp_emitter.dart                # C++ code emitter
└── platform/
    └── cpp/
        ├── dart2cpp_lowered.h          # runtime API (templates stay inline)
        ├── dart2cpp_*.cpp              # one copy of GC / scheduler / string pool
        └── build_runtime.sh            # packages libdart2cpp_runtime

test/                                   # Test suite (10 cases) + GC/leak verification
tool/                                   # Development utilities
sample/                                 # Conversion pipeline examples
docs/                                   # GC and leak analysis reports
```

## Key Transformations

### Class Methods → Static Functions

```cpp
// Dart:  class Dog { void speak() { print("Woof!"); } }
void Dog_speak(AnyGC this_);
```

### Virtual Dispatch via ClassInfo

```cpp
// Dart:  animal.speak();
animal->classInfo()->speak(animal);
```

### Closure Environment Classes

Automatically generates `ClosureEnv_N` classes for closures with captured variables, with Box types (`IntBox`, `ObjectBox<T>`, ...) for mutable value captures.

### Type Mapping

| Dart | C++ |
|------|---------|
| `List` | `List` |
| `Map` | `Map` |
| `Set` | `Set` |
| `Future<T>` | `Promise<T>` |

## Environment Variables

| Variable | Description |
|----------|-------------|
| `DART_SDK_BIN` | Override dart executable path (used by tools) |
| `DART_SDK_ROOT` | Override SDK root for platform dill resolution |

## Documentation

- **[docs/gc_leak_analysis.md](docs/gc_leak_analysis.md)** — C++ runtime GC mechanism and leak test report
- **[CLAUDE.md](CLAUDE.md)** — Development guide for AI assistants

## License

Internal project — see repository root for licensing details.
