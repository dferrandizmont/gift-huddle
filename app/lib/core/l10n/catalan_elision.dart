/// La «de» catalana delante de un nombre propio.
library;

/// Si «de» se apostrofa delante de [name]: ante vocal o h muda seguida de
/// vocal, también con tilde («d'Aritz», «d'Òscar», «d'Helena», «d'Irene»,
/// «d'Iu»). No ante la i o la u que suenan como consonante («de Iolanda»,
/// «de Iuri», «de Uadi», «de hiena»), ni ante un artículo que es parte del
/// nombre («de Els avis»).
bool catalanElides(String name) {
  var word = name.trim().toLowerCase();
  if (word.startsWith(_article)) return false;
  if (word.startsWith('h')) word = word.substring(1);
  if (word.isEmpty) return false;
  if (_openVowel.hasMatch(word)) return true;
  // «Iu» suena con la i como vocal; «Iuri», no.
  if (_iu.hasMatch(word)) return true;
  if (_semivowel.hasMatch(word)) return false;
  return _closeVowel.hasMatch(word) || _yAsVowel.hasMatch(word);
}

final _article = RegExp(r'(el|els) ');
final _openVowel = RegExp('^[aeoàáâäèéêëòóôöíìúù]');
final _closeVowel = RegExp('^[iuïü]');
final _iu = RegExp(r'^iu($|[^\p{L}])', unicode: true);
final _semivowel = RegExp(
  r'^(i[aeoàèéòó]|iu\p{L}|u[aeioàèéíòó])',
  unicode: true,
);
final _yAsVowel = RegExp('^y[^aeiouàèéíòóú]');

/// [text] con «de *nombre*» cambiado por «d'*nombre*» para los [names] que lo
/// piden.
String elideDe(String text, List<String> names) {
  var result = text;
  for (final name in names) {
    if (!catalanElides(name)) continue;
    // Solo la preposición entera: no la cola de otra palabra («Verde Aritz»).
    result = result.replaceAllMapped(
      RegExp(
        r'(?<![\p{L}])([Dd])e ' + RegExp.escape(name.trimLeft()),
        unicode: true,
      ),
      (m) => "${m[1]}'${name.trimLeft()}",
    );
  }
  return result;
}
