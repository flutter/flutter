// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter_tools_core/json.dart';
import 'package:test/test.dart';

void main() {
  const fieldKey = 'field';
  const secretKey = 'secret';
  const secretValue = 'super-sensitive-user-path-or-token';

  Matcher throwsFormatExceptionWith(String message) {
    return throwsA(
      isA<FormatException>().having(
        (FormatException e) => e.message,
        'message',
        allOf(contains(message), isNot(contains(secretValue))),
      ),
    );
  }

  group('ExtensionJsonParsing', () {
    group('requiredField', () {
      test('extracts present field with matching type', () {
        const json = <String, Object?>{fieldKey: 'value'};
        expect(json.requiredField<String>(fieldKey), 'value');
      });

      test('throws FormatException when key is missing or null for non-nullable type', () {
        const emptyJson = <String, Object?>{};
        expect(() => emptyJson.requiredField<String>(fieldKey), throwsFormatException);

        const nullJson = <String, Object?>{fieldKey: null};
        expect(() => nullJson.requiredField<String>(fieldKey), throwsFormatException);
      });

      test('throws FormatException when value has wrong type without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 42, secretKey: secretValue};
        expect(
          () => json.requiredField<String>(fieldKey),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              allOf(
                contains('Invalid "$fieldKey": expected String, got int.'),
                isNot(contains(secretValue)),
              ),
            ),
          ),
        );
      });
    });

    group('optionalField', () {
      test('extracts present field with matching type', () {
        const json = <String, Object?>{fieldKey: 'value'};
        expect(json.optionalField<String>(fieldKey, defaultValue: 'default'), 'value');
      });

      test('returns defaultValue when key is missing or null', () {
        const emptyJson = <String, Object?>{};
        expect(emptyJson.optionalField<String>(fieldKey, defaultValue: 'default'), 'default');
        expect(emptyJson.optionalField<String?>(fieldKey, defaultValue: null), isNull);

        const nullJson = <String, Object?>{fieldKey: null};
        expect(nullJson.optionalField<String>(fieldKey, defaultValue: 'default'), 'default');
        expect(nullJson.optionalField<String?>(fieldKey, defaultValue: 'fallback'), 'fallback');
      });

      test(
        'throws FormatException when non-null value has wrong type without leaking map contents',
        () {
          const json = <String, Object?>{fieldKey: 123, secretKey: secretValue};
          expect(
            () => json.optionalField<String>(fieldKey, defaultValue: 'default'),
            throwsA(
              isA<FormatException>().having(
                (FormatException e) => e.message,
                'message',
                allOf(
                  contains('Invalid "$fieldKey": expected String, got int.'),
                  isNot(contains(secretValue)),
                ),
              ),
            ),
          );
          expect(
            () => json.optionalField<String?>(fieldKey, defaultValue: null),
            throwsFormatException,
          );
        },
      );
    });

    group('nullableField', () {
      test('extracts present field or returns null when missing or null', () {
        const presentJson = <String, Object?>{fieldKey: 'value'};
        expect(presentJson.nullableField<String>(fieldKey), 'value');

        const emptyJson = <String, Object?>{};
        expect(emptyJson.nullableField<String>(fieldKey), isNull);

        const nullJson = <String, Object?>{fieldKey: null};
        expect(nullJson.nullableField<String>(fieldKey), isNull);
      });

      test('throws FormatException when non-null value has wrong type', () {
        const json = <String, Object?>{fieldKey: 123};
        expect(() => json.nullableField<String>(fieldKey), throwsFormatException);
      });
    });

    group('stringIterable', () {
      test('extracts list or set of strings', () {
        const listJson = <String, Object?>{
          fieldKey: <Object?>['a', 'b'],
        };
        expect(listJson.stringIterable(fieldKey), const <String>['a', 'b']);

        const setJson = <String, Object?>{
          fieldKey: <Object?>{'x', 'y'},
        };
        expect(setJson.stringIterable(fieldKey), const <String>['x', 'y']);
      });

      test('returns empty iterable or defaultValue when key is missing or null', () {
        const emptyJson = <String, Object?>{};
        expect(emptyJson.stringIterable(fieldKey), isEmpty);
        expect(
          emptyJson.stringIterable(fieldKey, defaultValue: const <String>['fallback']),
          const <String>['fallback'],
        );

        const nullJson = <String, Object?>{fieldKey: null};
        expect(nullJson.stringIterable(fieldKey), isEmpty);
        expect(
          nullJson.stringIterable(fieldKey, defaultValue: const <String>{'linux'}),
          const <String>{'linux'},
        );
      });

      test('throws FormatException when value is not an Iterable without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 'not-a-list', secretKey: secretValue};
        expect(
          () => json.stringIterable(fieldKey),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              allOf(
                contains('Invalid "$fieldKey": expected Iterable<String>, got String.'),
                isNot(contains(secretValue)),
              ),
            ),
          ),
        );
      });

      test(
        'throws FormatException when an element is not a String without leaking map contents',
        () {
          const json = <String, Object?>{
            fieldKey: <Object?>['valid', 42],
            secretKey: secretValue,
          };
          expect(
            () => json.stringIterable(fieldKey),
            throwsA(
              isA<FormatException>().having(
                (FormatException e) => e.message,
                'message',
                allOf(
                  contains('Invalid "$fieldKey" element: expected String, got int.'),
                  isNot(contains(secretValue)),
                ),
              ),
            ),
          );
        },
      );
    });

    group('stringMap', () {
      test('extracts present map with String keys and values', () {
        const json = <String, Object?>{
          fieldKey: <String, Object?>{'a': '1', 'b': '2'},
        };
        expect(json.stringMap(fieldKey), const <String, String>{'a': '1', 'b': '2'});
      });

      test('throws FormatException when key is missing or null without leaking map contents', () {
        const missingJson = <String, Object?>{secretKey: secretValue};
        expect(
          () => missingJson.stringMap(fieldKey),
          throwsFormatExceptionWith(
            'Missing required "$fieldKey" (expected Map<String, Object?>).',
          ),
        );

        const nullJson = <String, Object?>{fieldKey: null, secretKey: secretValue};
        expect(
          () => nullJson.stringMap(fieldKey),
          throwsFormatExceptionWith(
            'Missing required "$fieldKey" (expected Map<String, Object?>).',
          ),
        );
      });

      test('throws FormatException when value is not a Map without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 'not-a-map', secretKey: secretValue};
        expect(
          () => json.stringMap(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected Map<String, Object?>, got String.',
          ),
        );
      });

      test('throws FormatException when a value is not a String without leaking map contents', () {
        const json = <String, Object?>{
          fieldKey: <String, Object?>{'key': 42},
          secretKey: secretValue,
        };
        expect(
          () => json.stringMap(fieldKey),
          throwsFormatExceptionWith('Invalid "key" value: expected String, got int.'),
        );
      });
    });

    group('directoryUri', () {
      test('extracts present valid trailing-slash-terminated absolute file URI', () {
        const json = <String, Object?>{fieldKey: 'file:///path/to/dir/'};
        expect(json.directoryUri(fieldKey), Uri.parse('file:///path/to/dir/'));
      });

      test('extracts present valid Windows UNC directory file URI', () {
        const json = <String, Object?>{fieldKey: 'file://server/share/dir/'};
        expect(json.directoryUri(fieldKey), Uri.parse('file://server/share/dir/'));
      });

      test('throws FormatException when key is missing or null', () {
        const emptyJson = <String, Object?>{};
        expect(() => emptyJson.directoryUri(fieldKey), throwsFormatException);

        const nullJson = <String, Object?>{fieldKey: null};
        expect(() => nullJson.directoryUri(fieldKey), throwsFormatException);
      });

      test('throws FormatException when value is not a String without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 42, secretKey: secretValue};
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith('Invalid "$fieldKey": expected String, got int.'),
        );
      });

      test('throws FormatException when URI is relative without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 'relative/dir/', secretKey: secretValue};
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });

      test('throws FormatException when URI does not end with trailing slash without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 'file:///path/to/dir', secretKey: secretValue};
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });

      test('throws FormatException when URI is not a file: URI without leaking map contents', () {
        const json = <String, Object?>{fieldKey: 'http://example.com/dir/', secretKey: secretValue};
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });

      test('throws FormatException when URI has a query without leaking map contents', () {
        const json = <String, Object?>{
          fieldKey: 'file:///path/to/dir/?query=1',
          secretKey: secretValue,
        };
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });

      test('throws FormatException when URI has a fragment without leaking map contents', () {
        const json = <String, Object?>{
          fieldKey: 'file:///path/to/dir/#frag',
          secretKey: secretValue,
        };
        expect(
          () => json.directoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });
    });

    group('nullableDirectoryUri', () {
      test('extracts valid URI, returns null when absent, and rejects invalid', () {
        expect(const <String, Object?>{}.nullableDirectoryUri(fieldKey), isNull);
        expect(const <String, Object?>{fieldKey: null}.nullableDirectoryUri(fieldKey), isNull);
        expect(
          const <String, Object?>{fieldKey: 'file:///path/to/dir/'}.nullableDirectoryUri(fieldKey),
          Uri.parse('file:///path/to/dir/'),
        );
        expect(
          () => const <String, Object?>{
            fieldKey: 'file:///path/no_slash',
            secretKey: secretValue,
          }.nullableDirectoryUri(fieldKey),
          throwsFormatExceptionWith(
            'Invalid "$fieldKey": expected trailing-slash-terminated absolute file: URI.',
          ),
        );
      });
    });

    group('fileUri', () {
      test('extracts valid absolute file and Windows UNC URIs', () {
        expect(
          const <String, Object?>{fieldKey: 'file:///path/to/file.png'}.fileUri(fieldKey),
          Uri.parse('file:///path/to/file.png'),
        );
        expect(
          const <String, Object?>{fieldKey: 'file://server/share/file.png'}.fileUri(fieldKey),
          Uri.parse('file://server/share/file.png'),
        );
      });

      test('throws FormatException when key is missing, null, or not a String', () {
        expect(() => const <String, Object?>{}.fileUri(fieldKey), throwsFormatException);
        expect(
          () => const <String, Object?>{fieldKey: null}.fileUri(fieldKey),
          throwsFormatException,
        );
        expect(
          () => const <String, Object?>{fieldKey: 42, secretKey: secretValue}.fileUri(fieldKey),
          throwsFormatExceptionWith('Invalid "$fieldKey": expected String, got int.'),
        );
      });

      test('throws FormatException for invalid file URIs without leaking map contents', () {
        const invalidUris = <String>[
          'relative/file.png',
          'file:///path/to/dir/',
          'http://example.com/file.png',
          'file:///path/to/file.png?query=1',
          'file:///path/to/file.png#frag',
        ];
        for (final invalidUri in invalidUris) {
          expect(
            () => <String, Object?>{fieldKey: invalidUri, secretKey: secretValue}.fileUri(fieldKey),
            throwsFormatExceptionWith('Invalid "$fieldKey": expected absolute file: URI.'),
          );
        }
      });
    });

    group('stringSet', () {
      test('extracts unmodifiable set of unique strings', () {
        const json = <String, Object?>{
          fieldKey: <Object?>['a', 'b', 'a'],
        };
        final Set<String> result = json.stringSet(fieldKey);
        expect(result, const <String>{'a', 'b'});
        expect(() => result.add('c'), throwsUnsupportedError);
      });

      test('preserves whitespace and empty elements when rejectEmpty is false', () {
        const json = <String, Object?>{
          fieldKey: <Object?>[' a ', ''],
        };
        expect(json.stringSet(fieldKey), const <String>{' a ', ''});
      });

      test('returns empty set or defaultValue when key is missing or null', () {
        const emptyJson = <String, Object?>{};
        expect(emptyJson.stringSet(fieldKey), isEmpty);
        expect(
          emptyJson.stringSet(fieldKey, defaultValue: const <String>{'fallback'}),
          const <String>{'fallback'},
        );

        const nullJson = <String, Object?>{fieldKey: null};
        expect(nullJson.stringSet(fieldKey), isEmpty);
        expect(nullJson.stringSet(fieldKey, defaultValue: const <String>{'linux'}), const <String>{
          'linux',
        });
      });

      test('throws FormatException when value is not an Iterable', () {
        const json = <String, Object?>{fieldKey: 'not-a-list'};
        expect(
          () => json.stringSet(fieldKey),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains('Invalid "$fieldKey": expected Iterable<String>, got String.'),
            ),
          ),
        );
      });

      test('throws FormatException when an element is not a String', () {
        const json = <String, Object?>{
          fieldKey: <Object?>['valid', 42],
        };
        expect(
          () => json.stringSet(fieldKey),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains('Invalid "$fieldKey" element: expected String, got int.'),
            ),
          ),
        );
      });

      test('trims elements and deduplicates when trim is true', () {
        const json = <String, Object?>{
          fieldKey: <Object?>[' a ', 'a', 'b\t', ''],
        };
        expect(json.stringSet(fieldKey, trim: true), const <String>{'a', 'b', ''});
      });

      test('preserves whitespace when rejectEmpty is true and trim is false', () {
        const json = <String, Object?>{
          fieldKey: <Object?>['  padded  ', '   '],
        };
        expect(json.stringSet(fieldKey, rejectEmpty: true), const <String>{'  padded  ', '   '});
      });

      test('throws FormatException on empty element when rejectEmpty is true', () {
        const json = <String, Object?>{
          fieldKey: <Object?>['valid', ''],
        };
        expect(
          () => json.stringSet(fieldKey, rejectEmpty: true),
          throwsA(
            isA<FormatException>().having(
              (FormatException e) => e.message,
              'message',
              contains('Invalid "$fieldKey" element: expected non-empty String, got "".'),
            ),
          ),
        );
      });

      test('trims elements when rejectEmpty and trim are true', () {
        const json = <String, Object?>{
          fieldKey: <Object?>['  diagnostics  ', 'diagnostics', 'b\t'],
        };
        expect(json.stringSet(fieldKey, rejectEmpty: true, trim: true), const <String>{
          'diagnostics',
          'b',
        });
      });

      test('throws FormatException on empty or whitespace-only element when rejectEmpty and trim are true', () {
        for (final invalid in const <String>['', '   ', '\t\n']) {
          final json = <String, Object?>{
            fieldKey: <Object?>['valid', invalid],
          };
          expect(
            () => json.stringSet(fieldKey, rejectEmpty: true, trim: true),
            throwsA(
              isA<FormatException>().having(
                (FormatException e) => e.message,
                'message',
                contains('Invalid "$fieldKey" element: expected non-empty String, got "$invalid".'),
              ),
            ),
          );
        }
      });
    });

    test('parses real jsonDecode map and list structures', () {
      final decoded = jsonDecode(
        '{"name": "ext", "count": 3, "tags": ["one", "two"], '
        '"defines": {"FOO": "bar"}, "dir": "file:///path/to/dir/", "extra": null}',
      ) as Map<String, Object?>;
      expect(decoded.requiredField<String>('name'), 'ext');
      expect(decoded.optionalField<int>('count', defaultValue: 0), 3);
      expect(decoded.nullableField<String>('extra'), isNull);
      expect(decoded.stringIterable('tags'), const <String>['one', 'two']);
      expect(decoded.stringMap('defines'), const <String, String>{'FOO': 'bar'});
      expect(decoded.directoryUri('dir'), Uri.parse('file:///path/to/dir/'));
    });

    group('artifactUri and nullableArtifactUri', () {
      test('extracts non-root absolute file and directory URIs', () {
        const fileJson = <String, Object?>{fieldKey: 'file:///path/to/app.pkg'};
        const dirJson = <String, Object?>{fieldKey: 'file:///path/to/bundle/'};
        expect(fileJson.artifactUri(fieldKey), Uri.parse('file:///path/to/app.pkg'));
        expect(dirJson.artifactUri(fieldKey), Uri.parse('file:///path/to/bundle/'));
        expect(fileJson.nullableArtifactUri(fieldKey), Uri.parse('file:///path/to/app.pkg'));
        expect(dirJson.nullableArtifactUri(fieldKey), Uri.parse('file:///path/to/bundle/'));
      });

      test('handles missing and null values', () {
        const emptyJson = <String, Object?>{};
        const nullJson = <String, Object?>{fieldKey: null};
        expect(() => emptyJson.artifactUri(fieldKey), throwsFormatException);
        expect(() => nullJson.artifactUri(fieldKey), throwsFormatException);
        expect(emptyJson.nullableArtifactUri(fieldKey), isNull);
        expect(nullJson.nullableArtifactUri(fieldKey), isNull);
      });

      test('rejects non-String and invalid URIs without leaking map contents', () {
        const wrongTypeJson = <String, Object?>{fieldKey: 42, secretKey: secretValue};
        expect(
          () => wrongTypeJson.artifactUri(fieldKey),
          throwsFormatExceptionWith('Invalid "$fieldKey": expected String, got int.'),
        );
        expect(
          () => wrongTypeJson.nullableArtifactUri(fieldKey),
          throwsFormatExceptionWith('Invalid "$fieldKey": expected String?, got int.'),
        );

        for (final invalid in const <String>[
          'file:///',
          'file:///C:/',
          'file:///C:',
          'file:///c:/',
          'http://example.com/app.pkg',
          'relative/app.pkg',
          'file:///path/to/app.pkg?query=1',
          'file:///path/to/app.pkg#frag',
        ]) {
          final json = <String, Object?>{fieldKey: invalid, secretKey: secretValue};
          expect(
            () => json.artifactUri(fieldKey),
            throwsFormatExceptionWith(
              'Invalid "$fieldKey": must be a non-root absolute "file:" URI.',
            ),
          );
          expect(
            () => json.nullableArtifactUri(fieldKey),
            throwsFormatExceptionWith(
              'Invalid "$fieldKey": must be a non-root absolute "file:" URI.',
            ),
          );
        }
      });
    });

    test(
      'isValidArtifactUri accepts non-root file and directory URIs and rejects invalid URIs',
      () {
        expect(Uri.parse('file:///path/to/app.pkg').isValidArtifactUri, isTrue);
        expect(Uri.parse('file:///path/to/bundle/').isValidArtifactUri, isTrue);
        expect(Uri.parse('file:///C:/app').isValidArtifactUri, isTrue);
        expect(Uri.parse('file:///C:/app/').isValidArtifactUri, isTrue);
        expect(Uri.parse('file://server/share/app.pkg').isValidArtifactUri, isTrue);
        expect(Uri.parse('file:///').isValidArtifactUri, isFalse);
        expect(Uri.parse('file:///C:/').isValidArtifactUri, isFalse);
        expect(Uri.parse('file:///C:').isValidArtifactUri, isFalse);
        expect(Uri.parse('file:///c:/').isValidArtifactUri, isFalse);
        expect(Uri.parse('http://example.com/app.pkg').isValidArtifactUri, isFalse);
        expect(Uri.parse('relative/app.pkg').isValidArtifactUri, isFalse);
        expect(Uri.parse('file:///path/to/app.pkg?query=1').isValidArtifactUri, isFalse);
        expect(Uri.parse('file:///path/to/app.pkg#frag').isValidArtifactUri, isFalse);
      },
    );
  });
}
