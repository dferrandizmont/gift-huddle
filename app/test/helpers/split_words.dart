import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Las palabras partidas a mitad en lo que hay pintado: cada una con el texto
/// en el que está.
List<String> splitWords(WidgetTester tester) {
  final split = <String>[];
  final words = RegExp(r'[\p{L}\p{N}]+', unicode: true);
  for (final paragraph in tester.allRenderObjects.whereType<RenderParagraph>()) {
    if (!paragraph.attached || !paragraph.hasSize) continue;
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    for (final word in words.allMatches(text)) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: word.start, extentOffset: word.end),
      );
      if (boxes.length < 2) continue;
      final first = boxes.first;
      if (boxes.any((box) => box.top >= first.bottom - 2)) {
        split.add('${word[0]} en «$text»');
      }
    }
  }
  return split;
}
