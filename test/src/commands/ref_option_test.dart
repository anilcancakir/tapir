import 'package:dowel/dowel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tapir/src/commands/ref_option.dart';

DowelContext _context(Map<String, Object?> options, [BufferedOutput? output]) =>
    DowelContext.bare(MapInput(options), output ?? BufferedOutput());

DowelContext _argvContext(List<String> argv) {
  final ArgParser parser = ArgParser();
  addRefOptions(parser, refHelp: 'Ref token.');
  return DowelContext.bare(ArgvInput.parse(parser, argv), BufferedOutput());
}

void main() {
  group('addRefOptions', () {
    test('declares --ref, --find and --find-key, none mandatory', () {
      final ArgParser parser = ArgParser();
      addRefOptions(parser, refHelp: 'Ref token.');

      for (final String name in <String>['ref', 'find', 'find-key']) {
        expect(parser.options[name], isNotNull, reason: name);
        expect(parser.options[name]!.mandatory, isFalse, reason: name);
      }
      expect(parser.options['ref']!.help, 'Ref token.');
    });
  });

  group('readRefOption', () {
    test('passes --ref through', () {
      final (:ref, :error) = readRefOption(_context({'ref': 'e5'}));

      expect(ref, 'e5');
      expect(error, isNull);
    });

    test('turns --find into a text= selector', () {
      expect(readRefOption(_context({'find': 'Save'})).ref, 'text=Save');
    });

    test('turns --find-key into a key= selector', () {
      expect(
        readRefOption(_context({'find-key': 'save-button'})).ref,
        'key=save-button',
      );
    });

    test('keeps a label that contains = whole', () {
      expect(readRefOption(_argvContext(['--find=a=b'])).ref, 'text=a=b');
    });

    test('answers neither a ref nor an error when nothing is given', () {
      final (:ref, :error) = readRefOption(_context(const {}));

      expect(ref, isNull);
      expect(error, isNull);
    });

    test('counts an empty --ref as not given', () {
      expect(readRefOption(_context({'ref': ''})).ref, isNull);
      expect(
        readRefOption(_context({'ref': '', 'find': 'Save'})).ref,
        'text=Save',
      );
    });

    test('refuses more than one of the three, naming them', () {
      for (final Map<String, Object?> options in <Map<String, Object?>>[
        {'ref': 'e1', 'find': 'Save'},
        {'ref': 'e1', 'find-key': 'save'},
        {'find': 'Save', 'find-key': 'save'},
      ]) {
        final (:ref, :error) = readRefOption(_context(options));

        expect(ref, isNull, reason: '$options');
        expect(
          error,
          allOf(contains('--ref'), contains('--find'), contains('--find-key')),
          reason: '$options',
        );
      }
    });

    test('refuses an empty --find and an empty --find-key', () {
      for (final String name in <String>['find', 'find-key']) {
        final (:ref, :error) = readRefOption(_context({name: ''}));

        expect(ref, isNull, reason: name);
        expect(error, contains('--$name'), reason: name);
      }
    });
  });

  group('requireRefOption', () {
    test('returns the one target', () {
      final BufferedOutput output = BufferedOutput();

      final String? ref = requireRefOption(_context({'find': 'Save'}, output));

      expect(ref, 'text=Save');
      expect(output.content, isEmpty);
    });

    test('names all three options when there is no target', () {
      final BufferedOutput output = BufferedOutput();

      final String? ref = requireRefOption(_context(const {}, output));

      expect(ref, isNull);
      expect(
        output.content,
        allOf(
          contains('--ref'),
          contains('--find='),
          contains('--find-key'),
          contains('tapir:snap'),
        ),
      );
    });

    test('prints the conflict when two targets are given', () {
      final BufferedOutput output = BufferedOutput();

      final String? ref = requireRefOption(
        _context({'ref': 'e1', 'find': 'Save'}, output),
      );

      expect(ref, isNull);
      expect(output.content, contains('only one of'));
    });
  });
}
