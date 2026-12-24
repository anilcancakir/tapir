import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/tapir_run_command.dart';
import 'package:tapir/src/commands/tapir_settle_command.dart';

const Map<String, dynamic> _settled = <String, dynamic>{
  'settled': true,
  'elapsedMs': 300,
  'networkObserved': false,
};

const Map<String, dynamic> _busy = <String, dynamic>{
  'settled': false,
  'elapsedMs': 3000,
  'networkObserved': false,
  'reason': 'animation still running',
};

/// Stubs [DowelContext.callExtension] so tests never hit a real VM Service.
class _StubContext extends DowelContext {
  _StubContext({
    required DowelInput input,
    required DowelOutput output,
    this._response = _settled,
  }) : super.bare(input, output);

  final Map<String, dynamic> _response;
  String? lastMethod;
  Map<String, dynamic>? lastParams;

  @override
  Future<T> callExtension<T>(
    String method, [
    Map<String, dynamic>? params,
  ]) async {
    lastMethod = method;
    lastParams = params;
    return _response as T;
  }
}

/// Records the params of every extension call and answers [_busy].
final class _FakeVmClient implements VmServiceClient {
  final List<String> methods = <String>[];
  final List<Map<String, dynamic>> params = <Map<String, dynamic>>[];

  @override
  Future<String> getMainIsolateId() async => 'isolates/1';

  @override
  Future<T> callServiceExtension<T>(
    String method, {
    required String isolateId,
    Map<String, dynamic>? params,
  }) async {
    methods.add(method);
    this.params.add(params!);
    return _busy as T;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('TapirSettleCommand', () {
    test('is tapir:settle and boots connected', () {
      expect(TapirSettleCommand().name, 'tapir:settle');
      expect(TapirSettleCommand().boot, CommandBoot.connected);
      expect(TapirSettleCommand().description, isNotEmpty);
    });

    test('declares --timeoutMs (default 3000) and --json', () {
      final ArgParser parser = ArgParser();
      TapirSettleCommand().configure(parser);

      expect(parser.options['timeoutMs']!.defaultsTo, '3000');
      expect(parser.options.keys, contains('json'));
    });

    test('calls ext.tapir.settle with the timeout', () async {
      final _StubContext ctx = _StubContext(
        input: MapInput(const <String, dynamic>{'timeoutMs': '800'}),
        output: BufferedOutput(),
      );

      await TapirSettleCommand().handle(ctx);

      expect(ctx.lastMethod, 'ext.tapir.settle');
      expect(ctx.lastParams, <String, dynamic>{'timeoutMs': '800'});
    });

    test('prints one line and exits 0 once settled', () async {
      final BufferedOutput output = BufferedOutput();
      final _StubContext ctx = _StubContext(
        input: MapInput(const <String, dynamic>{}),
        output: output,
      );

      final int code = await TapirSettleCommand().handle(ctx);

      expect(code, 0);
      expect(output.content.trim().split('\n'), hasLength(1));
      expect(output.content, contains('Settled after 300 ms'));
    });

    test('exits 1 and names the reason when not settled', () async {
      final BufferedOutput output = BufferedOutput();
      final _StubContext ctx = _StubContext(
        input: MapInput(const <String, dynamic>{}),
        output: output,
        response: _busy,
      );

      final int code = await TapirSettleCommand().handle(ctx);

      expect(code, 1);
      expect(output.content, contains('Not settled after 3000 ms'));
      expect(output.content, contains('animation still running'));
    });

    test('--json prints the envelope and still exits 1', () async {
      final BufferedOutput output = BufferedOutput();
      final _StubContext ctx = _StubContext(
        input: MapInput(const <String, dynamic>{'json': true}),
        output: output,
        response: _busy,
      );

      final int code = await TapirSettleCommand().handle(ctx);

      expect(code, 1);
      expect(output.content, contains('"settled":false'));
      expect(output.content, contains('"reason":"animation still running"'));
      expect(output.content, isNot(contains('Not settled')));
    });

    test('runs as a tapir:run step and fails it when not settled', () async {
      final BufferedOutput output = BufferedOutput();
      final _FakeVmClient vm = _FakeVmClient();
      final ArgParser parser = ArgParser();
      TapirRunCommand().configure(parser);

      final int code = await TapirRunCommand().handle(
        DowelContext.connected(
          ArgvInput.parse(parser, <String>['settle --timeoutMs=900']),
          output,
          vm,
          registry: DowelRegistry()
            ..registerAll(<DowelCommand>[
              TapirRunCommand(),
              TapirSettleCommand(),
            ]),
        ),
      );

      expect(code, 1);
      expect(vm.methods, <String>['ext.tapir.settle']);
      expect(vm.params.single, containsPair('timeoutMs', '900'));
      expect(output.content, contains('[1/1] settle --timeoutMs=900 failed'));
    });
  });
}
