#!/usr/bin/env python3
"""把运行库和业务打成可一起加载的 wasm。

运行库只从 C 生成一次，缓存在 runtime.wasm。业务翻译单元各自再打成一份
wasm，导入运行库的 memory、函数表和运行时符号。改业务时传 --runtime-cache，
运行库源码没变就直接复用，不再把 C 运行库重走一遍链接。

这不是一份 WASI 程序。GC、字符串池、pin 栈、异常帧都只在运行库那一块
内存里。setjmp/longjmp 交给宿主。
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys

MEMORY = 32 * 1024 * 1024
RUNTIME_STACK = 256 * 1024
BIZ_STACK = 256 * 1024
BIZ_ORIGIN = 2 * 1024 * 1024
SLOT = 2 * 1024 * 1024
HEAP_START = 20 * 1024 * 1024
TABLE_SIZE = 262144
TABLE_STRIDE = 8192
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def run(cmd, **kwargs):
    print("+", " ".join(cmd))
    subprocess.check_call(cmd, **kwargs)


def capture(cmd):
    return subprocess.check_output(cmd, text=True, stderr=subprocess.STDOUT)


def find_toolchain():
    emcc = shutil.which("emcc")
    if not emcc:
        sys.exit("未找到 emcc。打包要用它自带的 wasm32 clang，不会走 emcc 的 WASI 驱动。")
    root = os.path.realpath(emcc)
    clang = sysroot = None
    for _ in range(6):
        root = os.path.dirname(root)
        candidate = os.path.join(root, "libexec", "llvm", "bin", "clang")
        candidate_sys = os.path.join(root, "libexec", "cache", "sysroot")
        if os.path.isfile(candidate) and os.path.isdir(candidate_sys):
            clang, sysroot = candidate, candidate_sys
            break
    if clang is None:
        sys.exit("emcc 旁边没有 wasm32 clang / sysroot")
    bindir = os.path.dirname(clang)
    tools = {
        "clang": clang,
        "ld": os.path.join(bindir, "wasm-ld"),
        "nm": os.path.join(bindir, "llvm-nm"),
        "wat2wasm": shutil.which("wat2wasm"),
        "wasm2wat": shutil.which("wasm2wat"),
        "objdump": shutil.which("wasm-objdump"),
        "sysroot": sysroot,
        "builtins": os.path.join(sysroot, "lib", "wasm32-emscripten", "libclang_rt.builtins.a"),
        "cc": shutil.which("cc") or shutil.which("clang"),
    }
    for key in ("ld", "nm", "wat2wasm", "wasm2wat", "objdump", "cc"):
        if not tools[key] or not (key == "cc" or os.path.isfile(tools[key]) or shutil.which(tools[key])):
            if key != "cc" and not os.path.isfile(tools[key]):
                sys.exit(f"缺少工具 {key}: {tools[key]}")
    if not os.path.isfile(tools["builtins"]):
        sys.exit(f"缺少编译器内建库 {tools['builtins']}")
    return tools


def parse_dump(path, objdump):
    text = capture([objdump, "-x", path])
    funcs = set(re.findall(r'func\[\d+\] <[^>]*> -> "([^"]+)"', text))
    data = {}
    for name, value in re.findall(
        r"global\[\d+\] i32 mutable=0 <([^>]+)> - init i32=(-?\d+)", text
    ):
        data[name] = int(value)
    return funcs, data, text


def undefined_symbols(nm, obj):
    out = capture([nm, "-u", obj])
    names = set()
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] == "U":
            names.add(parts[-1])
        elif len(parts) == 1:
            names.add(parts[0])
    return names


def compile_c(tools, src, obj, include_dirs, extra=None):
    cmd = [
        tools["clang"],
        "--target=wasm32-unknown-unknown",
        "-std=c11",
        "-O1",
        "-DNDEBUG",
        "-fno-builtin-setjmp",
        "-fno-optimize-sibling-calls",
        "-isystem",
        os.path.join(tools["sysroot"], "include"),
    ]
    for inc in include_dirs:
        cmd.extend(["-I", inc])
    if extra:
        cmd.extend(extra)
    cmd.extend(["-c", src, "-o", obj])
    run(cmd)


def link_wasm(tools, objs, out, **flags):
    cmd = [
        tools["ld"],
        "--no-entry",
        "--export-all",
        "--no-gc-sections",
        "--growable-table",
        f"--initial-memory={MEMORY}",
        f"--max-memory={MEMORY}",
        "-z",
        f"stack-size={flags['stack']}",
        f"--global-base={flags['global_base']}",
    ]
    if flags.get("table_base") is not None:
        cmd.append(f"--table-base={flags['table_base']}")
    if flags.get("import_memory"):
        cmd.extend(["--import-memory", "--import-table", "--allow-undefined", "--emit-relocs"])
    else:
        cmd.extend(["--export-memory", "--export-table", "--stack-first", "--allow-undefined"])
    cmd.extend(objs)
    cmd.extend(["-o", out])
    run(cmd)


def uleb5(value):
    out = bytearray(5)
    for i in range(5):
        out[i] = value & 0x7F
        value >>= 7
        if i < 4:
            out[i] |= 0x80
    if value:
        raise ValueError("address does not fit in 5-byte LEB")
    return bytes(out)


def read_uleb5(buf, at):
    if at + 5 > len(buf):
        raise ValueError("relocation past end of file")
    raw = buf[at : at + 5]
    if any(raw[i] & 0x80 == 0 for i in range(4)) or raw[4] & 0x80:
        raise ValueError(f"relocation at {at:#x} is not a padded 5-byte LEB")
    value = 0
    for i in range(5):
        value |= (raw[i] & 0x7F) << (7 * i)
    return value


def patch_memory_relocs(path, tools, addresses):
    text = capture([tools["objdump"], "-x", path])
    blob = bytearray(open(path, "rb").read())
    patched = 0
    for file_off, symbol in re.findall(
        r"R_WASM_MEMORY_ADDR_LEB offset=0x[0-9a-fA-F]+\(file=(0x[0-9a-fA-F]+)\) symbol=\d+ <([^>]+)>",
        text,
    ):
        if symbol not in addresses:
            sys.exit(f"{path} 的数据重定位 {symbol} 在运行库里没有地址")
        at = int(file_off, 16)
        addend = read_uleb5(blob, at)
        blob[at : at + 5] = uleb5(addresses[symbol] + addend)
        patched += 1
    if patched:
        with open(path, "wb") as f:
            f.write(blob)
    return patched


def patch_wat(path, tools, func_owner, module_name, grow_table):
    wat_path = path + ".wat"
    run([tools["wasm2wat"], path, "-o", wat_path])
    with open(wat_path, "r", encoding="utf-8") as f:
        wat = f.read()

    def repl(match):
        mod, name = match.group(1), match.group(2)
        if name in ("memory", "__indirect_function_table"):
            return match.group(0)
        if name in ("setjmp", "longjmp"):
            return f'(import "host" "{name}"'
        owner = func_owner.get(name)
        if owner is None or owner == module_name:
            return match.group(0)
        return f'(import "{owner}" "{name}"'

    wat = re.sub(r'\(import "([^"]+)" "([^"]+)"', repl, wat)
    if grow_table:
        wat2, n = re.subn(
            r"\(table \(\;0\;\) \d+ funcref\)",
            f"(table (;0;) {TABLE_SIZE} funcref)",
            wat,
            count=1,
        )
        if n != 1:
            wat2, n = re.subn(
                r"\(table \$__indirect_function_table \d+ funcref\)",
                f"(table $__indirect_function_table {TABLE_SIZE} funcref)",
                wat,
                count=1,
            )
        if n != 1:
            sys.exit(f"找不到可扩大的函数表: {path}")
        wat = wat2
    with open(wat_path, "w", encoding="utf-8") as f:
        f.write(wat)
    run([tools["wat2wasm"], wat_path, "-o", path])


def topo_modules(names, imports, entry):
    pending = set(names)
    ordered = []
    while pending:
        ready = [
            name for name in pending if imports.get(name, set()).isdisjoint(pending)
        ]
        if not ready:
            sys.exit("业务 wasm 的 import 有环，无法决定加载顺序: " + ", ".join(sorted(pending)))

        def rank(name):
            needed = any(name in imports.get(other, ()) for other in pending if other != name)
            # 被别人依赖的先加载；入口留到最后。
            return (name == entry, not needed, name)

        ready.sort(key=rank)
        ordered.append(ready[0])
        pending.remove(ready[0])
    return ordered


def imports_of(path, tools):
    text = capture([tools["objdump"], "-x", path])
    found = set()
    for line in text.splitlines():
        if "<-" not in line:
            continue
        right = line.split("<-", 1)[1].strip()
        if "." not in right:
            continue
        mod = right.split(".", 1)[0]
        if mod not in ("env", "host"):
            found.add(mod)
    return found


def build_host(tools, out_dir):
    host = os.path.join(out_dir, "wasm3_host")
    src_dir = os.path.join(ROOT, "third_party", "wasm3", "source")
    host_c = os.path.join(ROOT, "tool", "wasm3_host.c")
    skip = {
        "m3_api_wasi.c",
        "m3_api_uvwasi.c",
        "m3_api_meta_wasi.c",
        "m3_api_tracer.c",
        "m3_api_libc.c",
    }
    sources = [
        os.path.join(src_dir, name)
        for name in sorted(os.listdir(src_dir))
        if name.endswith(".c") and name not in skip
    ]
    newest = max(os.path.getmtime(p) for p in sources + [host_c])
    if os.path.isfile(host) and os.path.getmtime(host) >= newest:
        return host
    cmd = [tools["cc"], "-O2", "-std=c11", "-I", src_dir, host_c, *sources, "-o", host]
    run(cmd)
    return host


def runtime_inputs():
    roots = [os.path.join(ROOT, "lib", "platform", "c")]
    found = [os.path.abspath(__file__)]
    for root in roots:
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [name for name in dirnames if name != "work"]
            for name in filenames:
                if name.endswith((".c", ".h")):
                    found.append(os.path.join(dirpath, name))
    return found


def load_runtime_meta(cache_dir):
    meta_path = os.path.join(cache_dir, "runtime_link.json")
    with open(meta_path, "r", encoding="utf-8") as f:
        meta = json.load(f)
    wasm = os.path.join(cache_dir, "runtime.wasm")
    return {
        "wasm": wasm,
        "funcs": set(meta["funcs"]),
        "data": {name: int(addr) for name, addr in meta["data"].items()},
        "heap_base": int(meta["heap_base"]),
    }


def runtime_cache_fresh(cache_dir):
    wasm = os.path.join(cache_dir, "runtime.wasm")
    meta = os.path.join(cache_dir, "runtime_link.json")
    if not os.path.isfile(wasm) or not os.path.isfile(meta):
        return False
    built = min(os.path.getmtime(wasm), os.path.getmtime(meta))
    return all(os.path.getmtime(path) <= built for path in runtime_inputs())


def ensure_runtime(tools, cache_dir):
    """从 C 运行库生成 runtime.wasm。源码没变则复用缓存。"""
    os.makedirs(cache_dir, exist_ok=True)
    if runtime_cache_fresh(cache_dir):
        print("运行库 wasm 未变化，直接复用", os.path.join(cache_dir, "runtime.wasm"))
        return load_runtime_meta(cache_dir)

    print("从 C 运行库生成 runtime.wasm")
    work = os.path.join(cache_dir, "work")
    os.makedirs(work, exist_ok=True)
    runtime_inc = os.path.join(ROOT, "lib", "platform", "c")
    includes = [runtime_inc]
    support = os.path.join(runtime_inc, "wasm", "d2c_wasm_support.c")
    platform = os.path.join(runtime_inc, "wasm", "d2c_platform_wasm.c")
    unity = os.path.join(runtime_inc, "dart2c.c")
    compile_c(tools, support, os.path.join(work, "support.o"), includes)
    compile_c(
        tools,
        platform,
        os.path.join(work, "platform.o"),
        includes,
        ["-DD2C_PLATFORM_WASM"],
    )
    compile_c(
        tools,
        unity,
        os.path.join(work, "dart2c.o"),
        includes,
        ["-DD2C_PLATFORM_CUSTOM"],
    )
    common = [
        os.path.join(work, "dart2c.o"),
        os.path.join(work, "platform.o"),
        os.path.join(work, "support.o"),
        tools["builtins"],
    ]
    probe = os.path.join(work, "runtime_probe.wasm")
    link_wasm(tools, common, probe, stack=RUNTIME_STACK, global_base=RUNTIME_STACK)
    _, probe_data, _ = parse_dump(probe, tools["objdump"])
    runtime_end = probe_data.get("__heap_base")
    if runtime_end is None:
        sys.exit("运行库 wasm 没有 __heap_base")
    if runtime_end > BIZ_ORIGIN:
        sys.exit(f"运行库静态数据结束于 {runtime_end}，超过业务区起点 {BIZ_ORIGIN}")
    hole = HEAP_START - runtime_end
    hole_c = os.path.join(work, "hole.c")
    with open(hole_c, "w", encoding="utf-8") as f:
        f.write(
            "/* 把堆起点推到业务静态区之后。未初始化，不写入 data 段。 */\n"
            f"__attribute__((aligned(16))) char d2c_wasm_hole[{hole}];\n"
        )
    compile_c(tools, hole_c, os.path.join(work, "hole.o"), includes)
    runtime_wasm = os.path.join(cache_dir, "runtime.wasm")
    link_wasm(
        tools,
        common + [os.path.join(work, "hole.o")],
        runtime_wasm,
        stack=RUNTIME_STACK,
        global_base=RUNTIME_STACK,
    )
    if os.path.getsize(runtime_wasm) > 8 * 1024 * 1024:
        sys.exit("runtime.wasm 过大，保留区被写进了 data 段")
    runtime_funcs, runtime_data, _ = parse_dump(runtime_wasm, tools["objdump"])
    heap_base = runtime_data.get("__heap_base", 0)
    if heap_base < HEAP_START:
        sys.exit(f"堆起点 {heap_base} 仍落在业务区里")
    print(f"runtime data end {runtime_end}, heap {heap_base}, hole {hole}")
    # 表要在缓存里就扩大好。业务模块只改自己的 import，不再回写运行库。
    patch_wat(
        runtime_wasm,
        tools,
        {name: "env" for name in runtime_funcs},
        "env",
        grow_table=True,
    )
    with open(os.path.join(cache_dir, "runtime_link.json"), "w", encoding="utf-8") as f:
        json.dump(
            {
                "heap_base": heap_base,
                "funcs": sorted(runtime_funcs),
                "data": runtime_data,
            },
            f,
            indent=2,
            sort_keys=True,
        )
        f.write("\n")
    return load_runtime_meta(cache_dir)


def pack_business(tools, sources, includes, runtime, out, no_run):
    """把每个业务翻译单元打成一份 wasm，接到已经生成的运行库上。"""
    if not sources:
        sys.exit("没有业务翻译单元")
    os.makedirs(out, exist_ok=True)
    work = os.path.join(out, "work")
    os.makedirs(work, exist_ok=True)
    runtime_inc = os.path.join(ROOT, "lib", "platform", "c")
    include_dirs = [runtime_inc, *includes]
    support_src = os.path.join(runtime_inc, "wasm", "d2c_wasm_support.c")
    support_obj = os.path.join(work, "support.o")
    compile_c(tools, support_src, support_obj, include_dirs)

    runtime_funcs = runtime["funcs"]
    runtime_data = runtime["data"]
    heap_base = runtime["heap_base"]
    businesses = []
    for index, src in enumerate(sources):
        stem = os.path.splitext(os.path.basename(src))[0]
        obj = os.path.join(work, stem + ".o")
        compile_c(tools, src, obj, include_dirs)
        wasm = os.path.join(out, stem + ".wasm")
        link_wasm(
            tools,
            [obj, support_obj, tools["builtins"]],
            wasm,
            stack=BIZ_STACK,
            global_base=BIZ_ORIGIN + index * SLOT,
            table_base=TABLE_STRIDE * (index + 1),
            import_memory=True,
        )
        patch_memory_relocs(wasm, tools, runtime_data)
        funcs, data, _ = parse_dump(wasm, tools["objdump"])
        base = BIZ_ORIGIN + index * SLOT
        end = data.get("__heap_base", base)
        if end > base + SLOT or end > heap_base:
            sys.exit(f"{stem} 的静态区 [{base}, {end}) 超出槽位或堆")
        businesses.append({"name": stem, "wasm": wasm, "funcs": funcs, "obj": obj})

    func_owner = {name: "env" for name in runtime_funcs}
    for biz in businesses:
        for name in biz["funcs"]:
            if name in runtime_funcs or name.startswith("__"):
                continue
            prev = func_owner.get(name)
            if prev is not None and prev != biz["name"]:
                sys.exit(f"符号 {name} 同时由 {prev} 和 {biz['name']} 导出")
            func_owner[name] = biz["name"]

    for biz in businesses:
        undef = undefined_symbols(tools["nm"], biz["obj"])
        missing = []
        for name in undef:
            if name.startswith("__") or name in ("setjmp", "longjmp"):
                continue
            if name in runtime_data or name in func_owner:
                continue
            missing.append(name)
        if missing:
            sys.exit(biz["name"] + " 有未解析符号: " + ", ".join(sorted(missing)))

    for biz in businesses:
        patch_wat(biz["wasm"], tools, func_owner, biz["name"], grow_table=False)

    runtime_wasm = os.path.join(out, "runtime.wasm")
    if os.path.abspath(runtime["wasm"]) != os.path.abspath(runtime_wasm):
        shutil.copyfile(runtime["wasm"], runtime_wasm)

    deps = {biz["name"]: imports_of(biz["wasm"], tools) for biz in businesses}
    entry = next(
        (biz["name"] for biz in businesses if "__original_main" in biz["funcs"] or "main" in biz["funcs"]),
        None,
    )
    order = topo_modules([biz["name"] for biz in businesses], deps, entry)
    by_name = {biz["name"]: biz["wasm"] for biz in businesses}
    ordered = [runtime_wasm] + [by_name[name] for name in order]
    print("load order:", " ".join(os.path.basename(path) for path in ordered))
    with open(os.path.join(out, "modules.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(ordered) + "\n")

    host = build_host(tools, out)
    if not no_run:
        run([host, *ordered])


def main():
    parser = argparse.ArgumentParser(description="把运行库和每个业务 .c 打成 wasm 并用 wasm3 运行")
    parser.add_argument("--out", required=True)
    parser.add_argument("--include", action="append", default=[])
    parser.add_argument("--no-run", action="store_true")
    parser.add_argument(
        "--runtime-cache",
        help="运行库 wasm 缓存目录。业务翻译单元只编译自己的 wasm；运行库源码没变就复用。",
    )
    parser.add_argument("sources", nargs="+")
    args = parser.parse_args()

    tools = find_toolchain()
    out = os.path.abspath(args.out)
    if args.runtime_cache:
        runtime = ensure_runtime(tools, os.path.abspath(args.runtime_cache))
    else:
        runtime = ensure_runtime(tools, out)
    pack_business(tools, args.sources, args.include, runtime, out, args.no_run)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as exc:
        sys.exit(exc.returncode)
