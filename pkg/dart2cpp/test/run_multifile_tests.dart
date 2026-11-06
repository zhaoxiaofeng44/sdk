#!/usr/bin/env dart

/// 多文件 / 多 package C++ 发射测试驱动。
///
/// 每个用例是一个目录，内含入口 entry.dart（可 import 本地文件或 package:）。
/// 流程：
///   1. `dart run` 入口，记录 Dart VM 期望输出；
///   2. `dart compile kernel` 生成 dill；
///   3. emitCppFilesFromComponent 逐库生成 .cpp + 共享头 + build.sh；
///   4. 在项目内的 .dart_tool/dart2cpp_tests/ 中执行生成的 build.sh；
///   5. 运行二进制，过滤运行时诊断行后与期望输出逐行比对。
import 'dart:io';
import 'package:kernel/kernel.dart';

import '../lib/dart_to_cpp.dart';

/// 运行时诊断行（退出时 GC 统计），比对前过滤
bool _isRuntimeDiag(String line) =>
    line.startsWith('[GC:exit]') || line.contains('MallocStackLogging');

/// 过滤诊断行并去掉尾部空行
List<String> _normalize(String out) {
  final lines = out.split('\n').where((l) => !_isRuntimeDiag(l)).toList();
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  return lines;
}

class _Case {
  final String name;
  final String dir; // 相对 pkg/dart2cpp 的用例目录
  final String entry; // 入口文件名
  final String? packagesFile; // 可选 package_config.json 路径（相对用例目录）
  _Case(this.name, this.dir, this.entry, {this.packagesFile});
}

final List<_Case> _cases = [
  _Case('multifile_basic', 'test/multifile/basic', 'entry.dart'),
  _Case('multifile_pkgcase', 'test/multifile/pkgcase', 'entry.dart',
      packagesFile: 'package_config.json'),
  _Case('multifile_linkage', 'test/multifile/linkage', 'entry.dart'),
];

Future<bool> _runCase(_Case c, String pkgRoot, String dartExe) async {
  print('\n${'─' * 60}');
  print('📦 多文件用例: ${c.name}');

  final caseDir = '${pkgRoot}/${c.dir}';
  final entryPath = '$caseDir/${c.entry}';
  final artifactRoot = Directory('$pkgRoot/.dart_tool/dart2cpp_tests/multifile')
    ..createSync(recursive: true);
  final artifactDir = artifactRoot.createTempSync('${c.name}_');
  final dillPath = '${artifactDir.path}/${c.name}.dill';
  final outDir = '${artifactDir.path}/out';
  print('  📁 测试产物: ${artifactDir.path}');

  // 期望输出（Dart VM）
  final runArgs = <String>[];
  if (c.packagesFile != null) {
    runArgs.add('--packages=$caseDir/${c.packagesFile}');
  }
  final vmRun = await Process.run(dartExe, [...runArgs, entryPath]);
  if (vmRun.exitCode != 0) {
    print('  ❌ Dart VM 运行失败: ${vmRun.stderr}');
    return false;
  }
  final expected = _normalize(vmRun.stdout as String);

  // 1. Kernel 编译
  final kernelArgs = ['compile', 'kernel'];
  if (c.packagesFile != null) {
    kernelArgs.add('--packages=$caseDir/${c.packagesFile}');
  }
  kernelArgs.addAll([entryPath, '-o', dillPath]);
  final kc = await Process.run(dartExe, kernelArgs);
  if (kc.exitCode != 0) {
    print('  ❌ Kernel 编译失败: ${kc.stderr}');
    return false;
  }
  print('  ✅ Kernel 编译成功');

  // 2. 多文件 C++ 生成
  Component component;
  try {
    component = loadComponentFromBinary(dillPath);
  } catch (e) {
    print('  ❌ Kernel 加载失败: $e');
    return false;
  }
  CppEmissionResult emitted;
  try {
    emitted = emitCppFilesFromComponent(component, outDir,
        runtimeIncludeDir: '$pkgRoot/lib/platform/cpp', programName: c.name);
  } catch (e, st) {
    print('  ❌ C++ 生成异常: $e\n$st');
    return false;
  }
  print('  ✅ 生成 ${emitted.cppPaths.length} 个 .cpp + 头文件');
  print('     header: ${emitted.headerPath}');
  for (final p in emitted.cppPaths) {
    print('     cpp:    $p');
  }

  // 3. 使用交付产物 build.sh 编译 + 链接
  final buildScript = emitted.buildScriptPath;
  if (buildScript == null) {
    print('  ❌ 未生成 build.sh');
    return false;
  }
  final build = await Process.run(
    'bash',
    [buildScript],
    workingDirectory: outDir,
  );
  if (build.exitCode != 0) {
    print('  ❌ build.sh 编译/链接失败:\n${build.stdout}\n${build.stderr}');
    return false;
  }
  print('  ✅ build.sh 编译链接成功');

  // 4. 运行
  final binPath = '$outDir/${c.name}';
  final run = await Process.run(binPath, [], workingDirectory: outDir);
  if (run.exitCode != 0) {
    print('  ❌ 运行失败 (exit ${run.exitCode}):\n${run.stdout}\n${run.stderr}');
    return false;
  }
  final actual = _normalize(run.stdout as String);

  // 5. 比对
  if (expected.length == actual.length &&
      List.generate(expected.length, (i) => expected[i] == actual[i])
          .every((e) => e)) {
    print('  ✅ 输出一致 (${actual.length} 行)');
    return true;
  }
  print('  ❌ 输出不一致');
  print('  --- 期望 (${expected.length} 行) ---');
  expected.forEach((l) => print('    $l'));
  print('  --- 实际 (${actual.length} 行) ---');
  actual.forEach((l) => print('    $l'));
  return false;
}

Future<bool> _runCliModeSwitch(String pkgRoot, String dartExe) async {
  print('\n${'─' * 60}');
  print('📦 CLI 用例: multi-file → --single');

  final artifactRoot = Directory('$pkgRoot/.dart_tool/dart2cpp_tests')
    ..createSync(recursive: true);
  final artifactDir = artifactRoot.createTempSync('cli_mode_switch_');
  final outDir = Directory('${artifactDir.path}/out')..createSync();
  final source = '$pkgRoot/test/multifile/basic/entry.dart';
  final tool = '$pkgRoot/tool/convert_dual.dart';

  final multi = await Process.run(dartExe, [tool, source, outDir.path]);
  if (multi.exitCode != 0) {
    print('  ❌ 多文件 CLI 生成失败:\n${multi.stdout}\n${multi.stderr}');
    return false;
  }
  if (!File('${outDir.path}/build.sh').existsSync()) {
    print('  ❌ 多文件 CLI 未生成 build.sh');
    return false;
  }

  final single =
      await Process.run(dartExe, [tool, source, outDir.path, '--single']);
  if (single.exitCode != 0) {
    print('  ❌ 单文件 CLI 生成失败:\n${single.stdout}\n${single.stderr}');
    return false;
  }

  final stale = outDir.listSync().whereType<File>().where((file) {
    final name = file.uri.pathSegments.last;
    return name == 'build.sh' ||
        name.endsWith('.h') ||
        (name.endsWith('.cpp') && name != 'entry.cpp');
  }).toList();
  if (stale.isNotEmpty) {
    print('  ❌ --single 后残留多文件产物: ${stale.map((f) => f.path).join(', ')}');
    return false;
  }
  print('  ✅ --single 已清理旧多文件产物');
  return true;
}

Future<bool> _runIncrementalBuild(String pkgRoot, String dartExe) async {
  print('\n增量构建回归');
  final root = Directory('$pkgRoot/.dart_tool/dart2cpp_tests')
    ..createSync(recursive: true);
  final artifacts = root.createTempSync("incremental build's ");
  print('  测试产物: ${artifacts.path}');

  void check(bool condition, String message) {
    if (!condition) throw StateError(message);
  }

  Map<String, DateTime> mtimes(Iterable<String> paths) => {
        for (final path in paths)
          if (File(path).existsSync()) path: File(path).lastModifiedSync(),
      };

  try {
    final runtime = Directory("${artifacts.path}/runtime's copy")..createSync();
    final originalRuntime = Directory('$pkgRoot/lib/platform/cpp');
    for (final file
        in originalRuntime.listSync(recursive: true).whereType<File>()) {
      final rel = file.path.substring(originalRuntime.path.length + 1);
      // 运行库构建缓存属于产物，不能带进这份副本，否则冷构建会误判为已最新。
      if (rel.startsWith('.dart2cpp_runtime/')) continue;
      final target = File('${runtime.path}/$rel');
      target.parent.createSync(recursive: true);
      file.copySync(target.path);
    }
    final compilerLookup =
        await Process.run('bash', ['-c', 'command -v clang++']);
    check(compilerLookup.exitCode == 0, '找不到 clang++');
    final compilerPath = (compilerLookup.stdout as String).trim();
    final compilerDir = Directory("${artifacts.path}/tool chain's")
      ..createSync();
    var cxx = '${compilerDir.path}/clang++';
    Link(cxx).createSync(compilerPath);

    final source = '$pkgRoot/test/multifile/basic/entry.dart';
    final dartRun = await Process.run(dartExe, [source]);
    check(dartRun.exitCode == 0, 'Dart 输出失败: ${dartRun.stderr}');
    final expected = _normalize(dartRun.stdout as String).join('\n');
    final dill = '${artifacts.path}/basic.dill';
    final kernel =
        await Process.run(dartExe, ['compile', 'kernel', source, '-o', dill]);
    check(kernel.exitCode == 0, 'Kernel 编译失败: ${kernel.stderr}');
    final out = Directory("${artifacts.path}/output's files")..createSync();
    CppEmissionResult generate() =>
        emitCppFilesFromComponent(loadComponentFromBinary(dill), out.path,
            runtimeIncludeDir: runtime.path, programName: 'incremental');
    final emitted = generate();
    final script = emitted.buildScriptPath!;
    final binary = '${out.path}/incremental';
    final cache = Directory('${out.path}/.dart2cpp');
    final users = emitted.cppPaths
        .map((p) => './${File(p).uri.pathSegments.last}')
        .toSet();
    final runtimes = runtime
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.cpp'))
        .map((f) => f.path)
        .toSet();
    final all = {...runtimes, ...users};
    String objectFor(String source) =>
        '${cache.path}/${source.startsWith('./') ? 'user' : 'runtime'}.${source.split('/').last}.o';
    Map<String, DateTime> objectTimes() => mtimes(cache.existsSync()
        ? cache
            .listSync()
            .whereType<File>()
            .map((f) => f.path)
            .where((p) => p.endsWith('.o'))
        : <String>[]);

    Future<void> build(String label, Set<String> compiled,
        {bool link = true,
        bool compileFailure = false,
        bool linkFailure = false}) async {
      final before = objectTimes();
      final binaryBefore = mtimes([binary]);
      final timer = Stopwatch()..start();
      final result = await Process.run('bash', [script],
          workingDirectory: out.path, environment: {'CXX': cxx});
      timer.stop();
      check(result.exitCode != -9 && result.exitCode != 137,
          '$label 被 SIGKILL 中止，不继续测试');
      final output = result.stdout as String;
      final failures = compileFailure || linkFailure;
      check(failures ? result.exitCode != 0 : result.exitCode == 0,
          '$label exit=${result.exitCode}\n$output\n${result.stderr}');
      final actual = output
          .split('\n')
          .where((line) => line.startsWith('Compiling '))
          .map((line) => line.substring('Compiling '.length))
          .toList();
      check(
          actual.length == compiled.length &&
              actual.toSet().containsAll(compiled),
          '$label 编译对象不符: $actual，期望 $compiled');
      check(
          output.split('\n').where((l) => l.startsWith('Linking ')).length ==
              (link ? 1 : 0),
          '$label 链接次数不符: $output');
      // 对象/二进制只经 Compiling/Linking 分支落盘，行计数即完整信号；
      // mtime 秒级精度无法区分同秒内的先后两次写入，不做等值断言。
      final after = objectTimes();
      check(before.keys.every(after.containsKey), '$label 删除了旧对象');
      if (compileFailure) {
        check(
            mtimes([binary])[binary] == binaryBefore[binary], '$label 改写了旧二进制');
      } else if (!linkFailure) {
        check(File(binary).existsSync(), '$label 未生成二进制');
        // 文件系统 mtime 只有秒级精度：重链是否发生以 Linking 行计数为准，
        // mtime 仅用于捕捉 link=false 时的意外改写（尽力检查）。
        if (!link) {
          check(mtimes([binary])[binary] == binaryBefore[binary],
              '$label 意外改写了二进制');
        }
        final run = await Process.run(binary, [], workingDirectory: out.path);
        check(
            run.exitCode == 0 &&
                _normalize(run.stdout as String).join('\n') == expected,
            '$label 与 Dart 输出不一致: ${run.stdout}\n${run.stderr}');
      }
      if (linkFailure) {
        check(
            !File('${cache.path}/link.stamp').existsSync(), '$label 缓存了失败的链接');
      }
      print(
          '  $label: ${timer.elapsedMilliseconds}ms, compile=${actual.length}, link=${link ? 1 : 0}');
    }

    await build('cold', all);
    final generated = [emitted.headerPath, ...emitted.cppPaths, script];
    final unchanged = mtimes(generated);
    generate();
    check(unchanged.entries.every((e) => mtimes(generated)[e.key] == e.value),
        '相同内容重新生成改变了 mtime');
    await build('regenerate + hot', {}, link: false);

    final userFile = File(emitted.cppPaths.first);
    final userContent = userFile.readAsStringSync();
    userFile.writeAsStringSync('$userContent\n// incremental user edit\n');
    await build('one user cpp', {users.first});
    File(emitted.headerPath)
        .writeAsStringSync('\n// shared header edit\n', mode: FileMode.append);
    await build('shared header (runtime cached)', users);
    File('${runtime.path}/dart2cpp_lowered.h')
        .writeAsStringSync('\n// runtime header edit\n', mode: FileMode.append);
    await build('runtime header', all);
    final runtimeFile = File(runtimes.first);
    runtimeFile.writeAsStringSync('\n// runtime source edit\n',
        mode: FileMode.append);
    await build('one runtime cpp', {runtimeFile.path});

    final alternate = Directory("${artifacts.path}/alternate compiler's")
      ..createSync();
    cxx = '${alternate.path}/clang++';
    Link(cxx).createSync(compilerPath);
    await build('compiler change', all);
    await build('compiler hot', {}, link: false);
    File(script).writeAsStringSync('\n# script edit\n', mode: FileMode.append);
    // 业务 build.sh 的内容只进入用户对象指纹；运行库由 build_runtime.sh 自己的指纹覆盖。
    await build('script change', users);

    final extra = File("${runtime.path}/extra runtime's.cpp");
    extra.writeAsStringSync('int incremental_build_probe() { return 1; }\n');
    await build('add runtime source', {extra.path});
    extra.deleteSync();
    await build('remove runtime source', {});
    await build('removed source hot', {}, link: false);
    File(objectFor(users.first)).deleteSync();
    await build('missing object', {users.first});

    final object = File(objectFor(users.first));
    final goodBytes = object.readAsBytesSync();
    userFile.writeAsStringSync('#error incremental build failure\n');
    await build('compile failure', {users.first},
        link: false, compileFailure: true);
    final remainingBytes = object.readAsBytesSync();
    check(
        goodBytes.length == remainingBytes.length &&
            List.generate(
                    goodBytes.length, (i) => goodBytes[i] == remainingBytes[i])
                .every((v) => v),
        '编译失败损坏了成功缓存');
    userFile.writeAsStringSync(userContent);
    await build('compile recovery', {users.first});

    extra.writeAsStringSync(
        'void incremental_missing();\nvoid incremental_probe() { incremental_missing(); }\n');
    // 未定义符号在运行库链接阶段失败，业务脚本还没打印 Linking。
    await build('link failure', {extra.path}, link: false, linkFailure: true);
    await build('link failure retry', {}, link: false, linkFailure: true);
    extra.deleteSync();
    await build('link recovery', {});
    await build('final hot', {}, link: false);
    return true;
  } catch (e, st) {
    print('  增量构建失败: $e\n$st');
    return false;
  }
}

Future<void> main() async {
  // pkg/dart2cpp 根目录（本脚本位于 test/ 下），规范化路径
  final scriptDir = File(Platform.script.toFilePath()).parent.path;
  final pkgRoot = Directory('$scriptDir/..').resolveSymbolicLinksSync();
  final dartExe =
      Platform.environment['DART_SDK_BIN'] ?? Platform.resolvedExecutable;

  var pass = 0;
  final results = <String, bool>{};
  for (final c in _cases) {
    final ok = await _runCase(c, pkgRoot, dartExe);
    results[c.name] = ok;
    if (ok) pass++;
  }
  final cliOk = await _runCliModeSwitch(pkgRoot, dartExe);
  results['cli_mode_switch'] = cliOk;
  if (cliOk) pass++;
  final incrementalOk = await _runIncrementalBuild(pkgRoot, dartExe);
  results['incremental_build'] = incrementalOk;
  if (incrementalOk) pass++;

  print('\n${'=' * 60}');
  print('多文件测试汇总: $pass / ${results.length} 通过');
  results.forEach((name, ok) {
    print('  ${ok ? '✅' : '❌'} $name');
  });
  if (pass != results.length) exitCode = 1;
}
