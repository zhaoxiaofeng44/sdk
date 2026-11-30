# tc sample

Example tc source and the compile-to-C pipeline. Syntax matches Dart. The program runs as the generated C binary.

## Directory Structure

```
sample/
├── src/
│   ├── hello.tc   # tc source
│   └── hello.dart # same program, kept so older commands still parse
└── README.md
```

## Quick Start

```bash
dart tool/tc.dart sample/src/hello.tc sample/output
bash sample/output/build.sh && sample/output/hello
```

This will:

1. Stage `.tc` to a temporary `.dart` tree and parse it with the Dart frontend
2. Emit C11 — one `.c` per library, plus `<program>.h` and `build.sh`

The generated C depends on `lib/platform/c/dart2c.h`.

Single-file emission:

```bash
dart tool/tc.dart sample/src/hello.tc sample/output --single
clang -std=c11 sample/output/hello.c lib/platform/c/dart2c.c -I lib/platform/c -o sample/output/hello
```

## Adding examples

1. Add a `.tc` file under `sample/src/`. Relative imports use the `.tc` suffix and must live in that directory.
2. Run `dart tool/tc.dart sample/src/<name>.tc sample/output`
3. Build with `sample/output/build.sh`
