# 项目上下文

dart2cpp 把 Dart 源码编译成 C11。入口是 Kernel AST，发射器按语法节点写 C，运行时在 `lib/platform/c/`。

## 技术栈

- Dart SDK ≥ 3.0
- 目标语言：C11（clang / gcc）
- Kernel AST（`kernel`、`_fe_analyzer_shared`，本地 path）

## 布局

- `lib/restorer/`：类层次、虚表、闭包与泛型收集，以及 C 发射
- `lib/platform/c/`：标记-清除 GC、集合、字符串、异步、native
- `test/`：生成、编译、与 `dart run` 对照
- `tool/`：`convert_dual.dart` 把一份 Dart 源码转成多文件 C

## 约定

- 类方法是带 `this` 的静态函数，虚调用走 `ClassInfo` 函数指针
- 泛型类型参数擦成 `DVal`
- 异步是 `Promise` 加状态机，不是 C++ 协程
- 公共 API 仍叫 `emitCppFromComponent` / `CppEmitter`，产出的是 C
