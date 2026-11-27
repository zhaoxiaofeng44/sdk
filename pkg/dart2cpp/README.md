# dart2cpp

A Dart-to-C11 compiler that transforms Dart source code into lowered C via Kernel AST.

## Overview

The pipeline compiles Dart source to Kernel AST, then emits C11 with OOP lowering transformations:

- Classes → `XValue` structs + static functions
- Virtual dispatch → `ClassInfo` vtable (typed function pointers)
- Closures → environment structs with captured variable boxing
- Async/await → state machine coroutines (`Promise` + scheduler)
- Memory → mark-and-sweep GC (`AnyGC` base + `gc_collect`)
- Exceptions → `DExFrame` setjmp/longjmp frames

## Quick Start

### Prerequisites

- Dart SDK ≥ 3.0.0
- C11 compiler (clang / gcc)

### Run Tests

```bash
dart test/run_all_restorer_tests.dart   # Kernel compile → C generate → strict C11 compile
./test/run_all_c_tests.sh               # Compile & run generated C programs (ASan/UBSan, diff vs dart run)
dart test/run_multifile_tests.dart      # Multi-file / multi-package emission (runtime diff vs dart run)
./test/run_gc_leak_tests.sh             # GC semantics, exit-time leak measurement (ASan/LSan/UBSan)
```

Multi-file test artifacts are built and executed under
`.dart_tool/dart2cpp_tests/` in this project.

### Convert a Dart File

```bash
dart tool/convert_dual.dart <source.dart> <output_dir>
```

By default this emits **multiple C files** — one `.c` per Dart library the
entry imports (local files and `package:` libraries), plus a shared header and a
build script. The script archives those sources into a business library and
links the shared runtime:

```
<output_dir>/
├── <program>.h        # shared declarations (all libraries)
├── <program>.c        # entry library (contains main)
├── <lib>.c            # one per imported library
├── lib<program>.a     # business library (produced by build.sh)
├── <program>          # executable linked against the shared runtime
└── build.sh           # incremental compile & link (.o cache in .dart2cpp)
```

The runtime is a separate library. `build_runtime.sh` builds it once beside
the headers; every business `build.sh` that uses the same runtime directory
links that copy instead of compiling the runtime again:

```
lib/platform/c/.dart2cpp_runtime/
├── libdart2c_runtime.a       # static runtime (ASan, fully static)
└── libdart2c_runtime.dylib   # shared runtime (.so on Linux)
```

Process-wide state — the GC heap, the scheduler, the string pool, and the
print sink — has a single definition in that shared library. Additional
business libraries built with `-shared` against it see the same heap.

```bash
bash lib/platform/c/build_runtime.sh
bash <output_dir>/build.sh && <output_dir>/<program>
```

Options:

- `--single` — emit one combined `.c` (legacy layout).
- `--packages=<package_config.json>` — resolve `package:` imports.

Generated C includes `lib/platform/c/dart2c.h`. Link the runtime
library; the headers alone do not contain the heap or the string pool:

```bash
clang -std=c11 -I lib/platform/c <output>.c \
  lib/platform/c/.dart2cpp_runtime/libdart2c_runtime.dylib -o <output>
```

### Programmatic API

```dart
import 'package:dart2cpp/dart_to_cpp.dart';

// Single combined source string.
String cSource = emitCppFromComponent(component);

// Multi-file: one .c per library + shared header + build.sh.
CppEmissionResult result = emitCppFilesFromComponent(
  component,
  outDir,
  // Relative paths are resolved from the generator's working directory.
  runtimeIncludeDir: '/absolute/path/to/dart2cpp/lib/platform/c',
);
```

## Project Structure

```
lib/
├── dart_to_cpp.dart          # Public API re-exports
├── restorer/
│   ├── dart_restorer.dart    # Analyzer: class hierarchy, vtables, closure envs,
│   │                         # generic specialization collection
│   ├── cpp_emitter.dart      # C11 code emitter (AST visitors → C)
│   └── c_lower.dart          # Semantic/ABI normalization passes
└── platform/
    └── c/
        ├── dart2c.c          # Runtime unity translation unit
        ├── dart2c.h          # Runtime public header
        ├── build_runtime.sh  # Shared runtime build (static + dylib)
        └── src/              # Runtime modules (gc/collections/string/async/...)

test/                          # Test suite + GC/leak verification
tool/                          # Development utilities
sample/                        # Conversion pipeline examples
```

## Testing

All test cases pass: Kernel compile → C generation → strict C11 compilation:

```bash
dart test/run_all_restorer_tests.dart
```

Runtime verification (compile & run generated programs under ASan/UBSan,
output diffed against `dart run`):

```bash
./test/run_all_c_tests.sh
```

Multi-file / multi-package emission (per-library `.c` + shared header, runtime
output diffed against `dart run`, incremental build regression):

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

## Development Tools

- `dart tool/convert_dual.dart <src.dart> <out_dir> [--single] [--packages=<pc>]` — convert Dart to C (default: multi-file)
- `dart tool/gen_cpp.dart [test_name]` — generate C to /tmp for inspection
- `dart tool/inspect_kernel.dart <dill> <class>` — inspect Kernel AST

### Environment Variables

- `DART_SDK_BIN` — override the dart executable path (used by tools)
- `DART_SDK_ROOT` — override the SDK root for platform dill resolution
- `D2C_DUMP_PRELOWER` — dump pre-lowering C for debugging
- `D2C_TRACE_PASSES` — trace which c_lower passes mutate the output

## Dependencies

- `kernel`: Dart Kernel AST (via local path override)
- `_fe_analyzer_shared`: Frontend analyzer shared components (via local path override)
