// 静态守卫：`Future<void>` 成员的表达式体不得直接返回 `Future.wait(...)`。
//
// 背景（issue #41，v3.0.26 线上事故）：
//
//   Future<void> get startupRestored => Future.wait([a.future, b.future]);
//
// `void` 是 top type，`Future<List<void>>` 能**静默**赋给 `Future<void>`，
// analyzer 一声不吭；但调用方在 `Future<void>` 静态视角下写
//
//   await x.startupRestored.timeout(const Duration(seconds: 3), onTimeout: () {});
//
// 时，泛型实参在运行期取自**接收者的 reified 类型**（`List<void>`），于是要
// 校验 `() => FutureOr<List<void>>`，而 `() {}` 的闭包类型是 `() => Null`，
// 不满足 → 抛
//   type '() => Null' is not a subtype of type '(() => FutureOr<List<void>>)?'
//   of 'onTimeout'
// 异常在 `await` 处直接抛出，开机自启一次都不播，且日志只有一行「未捕获异步
// 异常」，非常难联想。**JIT 与 AOT 都会炸**（AOT 是线上实际形态）。
//
// 正确写法是包一层 async（返回对象才会真的 reify 成 `Future<void>`）：
//
//   Future<void> get startupRestored async {
//     await Future.wait<void>([a.future, b.future]);
//   }
//
// 行为层面的守卫在 `test/controllers/player_startup_restore_race_test.dart`
// （真 controller 跑 `onTimeout: () {}` 与「冷启动续播不被身份通知连坐」）。
// 本文件只做**源码级**兜底：以后任何地方再用那种一行式，CI 立刻红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// `Future<void>` 成员（getter 或方法）的表达式体直接返回 `Future.wait(...)`。
final _expressionBodiedWait = RegExp(
  r'Future<void>\s+(?:get\s+)?\w+\s*(?:\([^)]*\))?\s*=>\s*Future\.wait\b',
);

void main() {
  test('lib 下不得出现 `Future<void> x => Future.wait(...)` 式写法', () {
    final lib = Directory('lib');
    expect(
      lib.existsSync(),
      isTrue,
      reason: '测试须在包根目录运行（flutter test 的默认工作目录）',
    );

    final offenders = <String>[];
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        // 跳过注释行：本仓库的说明性注释里会出现这种写法的示意。
        if (line.trimLeft().startsWith('//')) continue;
        if (_expressionBodiedWait.hasMatch(line)) {
          offenders.add('${entity.path}:${i + 1}  ${line.trim()}');
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          '这些成员的声明类型是 Future<void>，但表达式体返回的是 '
          'Future<List<void>>/Future<其他非 void>：void 是 top type，能静默赋给 '
          'Future<void>，可一旦调用方写 `.timeout(.., onTimeout: () {})`，'
          '运行期就会因 reified 泛型实参不符抛 TypeError（issue #41 开机自启'
          '全灭）。请改成 async 包一层：\n'
          '  Future<void> foo() async { await Future.wait<void>([...]); }\n'
          '命中：\n${offenders.join('\n')}',
    );
  });
}
