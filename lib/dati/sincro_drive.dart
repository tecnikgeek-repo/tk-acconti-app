// Sincronizzazione con Google Drive, come tk-note e tk-clienti: ogni dispositivo scrive il SUO file
// («acconti-dati-<dispositivo>.json») con tutti i suoi dati e legge quelli degli altri, così due dispositivi non si
// cancellano a vicenda. Di ogni cliente, progetto, acconto e segnalatore vale l'ultima modifica (updatedAt), cosa per
// cosa, mai il file intero. Le cancellazioni restano fra gli «eliminati» (per un anno), così un altro dispositivo non
// le fa ricomparire.
//
// Il formato dei dati è quello che usava il sito (clienti con dentro «siti» e «acconti», segnalatori, eliminati):
// l'unione che prima faceva il plugin ora la fa [unisciDocumenti], uguale su telefono e computer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'archivio.dart';
import 'modelli.dart';

class FileNuvola {
  FileNuvola(this.id, this.nome, this.cambiato);
  final String id, nome;
  final DateTime cambiato;
}

/// Lo spazio online (Google Drive; nelle prove uno finto).
abstract class Nuvola {
  Future<List<FileNuvola>> elenco();
  Future<String> leggiTesto(FileNuvola f);

  /// Scrive un file; [esistente] = quello da sostituire.
  Future<void> carica(String nome, File f, {FileNuvola? esistente});
  Future<void> elimina(FileNuvola f);
}

/// Quello che la sincronizzazione ricorda fra un giro e l'altro (nell'app: le Impostazioni).
abstract class MemoriaSincro {
  Map<String, int> get driveLetti;
  String get driveImpronta;
  Future<void> salvaDriveLetti(Map<String, int> letti, String impronta);
}

const prefissoFile = 'acconti-dati-';
const _app = 'tk-acconti';
const _formato = 1;

/// Le cancellazioni si ricordano per un anno, poi si dimenticano (come tk-ftp).
const durataEliminati = 365 * 24 * 3600 * 1000;

class SincroAcconti {
  SincroAcconti(this.a, this.imp, this.nuvola, this.dispositivo, this.temp);

  final Archivio a;
  final MemoriaSincro imp;
  final Nuvola nuvola;
  final String dispositivo;
  final Directory temp;

  String get mioFile => '$prefissoFile$dispositivo.json';

  /// Dopo [esegui]: quanti altri dispositivi scrivono su questo spazio e quando l'ultimo l'ha fatto.
  int altri = 0;
  DateTime? ultimoAltri;

  /// Un giro completo. Restituisce true se sul telefono è cambiato qualcosa durante il giro (va rimandato).
  Future<bool> esegui() async {
    final inizio = adesso();
    final files = await nuvola.elenco();
    final degliAltri = files.where((f) => f.nome.startsWith(prefissoFile) && f.nome != mioFile).toList();
    altri = degliAltri.length;
    ultimoAltri = degliAltri.isEmpty ? null : degliAltri.map((f) => f.cambiato).reduce((x, y) => x.isAfter(y) ? x : y);
    final letti = imp.driveLetti;
    final remoti = <Map<String, dynamic>>[];
    for (final f in degliAltri) {
      // già unito così com'è: non serve rileggerlo
      if (letti[f.nome] == f.cambiato.millisecondsSinceEpoch) continue;
      final m = jsonDecode(await nuvola.leggiTesto(f)) as Map<String, dynamic>;
      // una versione futura dell'app: non la capisco, quindi non tocco niente
      if (m['app'] != _app || m['formato'] != _formato) {
        throw 'Aggiorna tk-acconti: un altro dispositivo ha una versione più nuova.';
      }
      remoti.add((m['dati'] as Map).cast<String, dynamic>());
    }
    var ancora = false;
    if (remoti.isNotEmpty) {
      final unito = unisciDocumenti([a.documento(await a.tracce()), ...remoti], ora: inizio);
      ancora = await a.applica(unito, inizio);
    }

    final testo = jsonEncode({'app': _app, 'formato': _formato, 'dati': a.documento(await a.tracce())});
    final impronta = sha256.convert(utf8.encode(testo)).toString();
    final esistente = files.where((f) => f.nome == mioFile).firstOrNull;
    if (esistente == null || impronta != imp.driveImpronta) {
      final mio = File(p.join(temp.path, mioFile));
      await mio.writeAsString(testo, flush: true);
      try {
        await nuvola.carica(mioFile, mio, esistente: esistente);
      } finally {
        await mio.delete();
      }
    }
    await imp.salvaDriveLetti({for (final f in degliAltri) f.nome: f.cambiato.millisecondsSinceEpoch}, impronta);
    return ancora;
  }

  /// Elimina quello che tk-acconti tiene online (solo i suoi file: lo spazio è quello di tk-acconti su telefoni e computer).
  Future<void> svuota() async {
    for (final f in await nuvola.elenco()) {
      if (f.nome.startsWith(prefissoFile)) await nuvola.elimina(f);
    }
    await imp.salvaDriveLetti(const {}, '');
  }
}

// ───────────────────────── unione dei documenti ─────────────────────────

typedef _Rec = Map<String, dynamic>;

int _n(Object? v) => v is num ? v.toInt() : (int.tryParse('$v') ?? 0);
String _s(Object? v) => v == null ? '' : '$v';
List<_Rec> _lista(Object? v) => v is List ? [for (final x in v.whereType<Map>()) x.cast<String, dynamic>()] : [];
String _nome(Object? v) => _s(v).trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Il più recente dei due; a parità di data vince sempre lo stesso su tutti i dispositivi.
_Rec _vincente(_Rec x, _Rec y) {
  final ux = _n(x['updatedAt']), uy = _n(y['updatedAt']);
  if (ux != uy) return ux > uy ? x : y;
  return jsonEncode(x).compareTo(jsonEncode(y)) >= 0 ? x : y;
}

/// Unisce due elenchi di schede. Stesso id = stessa scheda. Al primo allineamento (dati nati su due dispositivi senza
/// sincronizzazione, o importati da un backup) due schede con id diversi sono la stessa se [somiglia] dà lo stesso
/// risultato e nessuno dei due id compare dall'altra parte: resta l'id più piccolo, così tutti i dispositivi scelgono
/// lo stesso. [figli] unisce quello che c'è dentro (progetti di un cliente, acconti di un progetto).
List<_Rec> _unisciLista(List<_Rec> a, List<_Rec> b,
    {required String Function(_Rec) somiglia, _Rec Function(_Rec unito, _Rec x, _Rec y)? figli, Map<String, String>? alias}) {
  final idsA = {for (final r in a) _s(r['id'])};
  final idsB = {for (final r in b) _s(r['id'])};
  final out = [for (final r in a) Map<String, dynamic>.of(r)];
  final indice = {for (var i = 0; i < out.length; i++) _s(out[i]['id']): i};
  final abbinati = <int>{};
  for (final y in b) {
    final id = _s(y['id']);
    if (id.isEmpty) continue;
    var i = indice[id];
    if (i == null) {
      final s = somiglia(y);
      if (s.isNotEmpty) {
        for (var j = 0; j < out.length; j++) {
          final xid = _s(out[j]['id']);
          if (abbinati.contains(j) || !idsA.contains(xid) || idsB.contains(xid)) continue;
          if (somiglia(out[j]) == s) {
            i = j;
            break;
          }
        }
      }
    }
    if (i == null) {
      out.add(Map<String, dynamic>.of(y));
      indice[id] = out.length - 1;
      continue;
    }
    final x = out[i];
    final xid = _s(x['id']);
    final canonico = xid.compareTo(id) <= 0 ? xid : id;
    if (xid != id) {
      abbinati.add(i);
      alias?[xid == canonico ? id : xid] = canonico;
    }
    var r = <String, dynamic>{..._vincente(x, y), 'id': canonico};
    if (figli != null) r = figli(r, x, y);
    out[i] = r;
    indice[canonico] = i;
    indice[id] = i;
  }
  return out;
}

_Rec _unisciDue(_Rec a, _Rec b) {
  final alias = <String, String>{};
  final segnalatori = _unisciLista(_lista(a['segnalatori']), _lista(b['segnalatori']),
      somiglia: (r) => _nome(r['nome']), alias: alias);
  String segnalatore(Object? id) {
    var s = _s(id);
    for (var giri = 0; alias.containsKey(s) && giri < 20; giri++) {
      s = alias[s]!;
    }
    return s;
  }

  _Rec acconti(_Rec unito, _Rec x, _Rec y) => unito
    ..['acconti'] = _unisciLista(_lista(x['acconti']), _lista(y['acconti']),
        somiglia: (r) => '${(r['importo'] as num? ?? 0).toDouble()}|${_s(r['data'])}');

  final clienti = _unisciLista(_lista(a['clienti']), _lista(b['clienti']),
      somiglia: (r) => _nome(r['nome']),
      figli: (unito, x, y) => unito
        ..['siti'] = _unisciLista(_lista(x['siti']), _lista(y['siti']),
            somiglia: (r) => '${_nome(r['nome'])}|${_nome(r['url'])}', figli: acconti));
  for (final c in clienti) {
    for (final s in _lista(c['siti'])) {
      if (_s(s['segnalatoreId']).isNotEmpty) s['segnalatoreId'] = segnalatore(s['segnalatoreId']);
    }
  }
  final eliminati = <String, _Rec>{};
  for (final e in [..._lista(a['eliminati']), ..._lista(b['eliminati'])]) {
    final k = '${_s(e['tipo'])}:${_s(e['id'])}';
    if (_n(e['at']) > _n(eliminati[k]?['at'])) eliminati[k] = {'tipo': _s(e['tipo']), 'id': _s(e['id']), 'at': _n(e['at'])};
  }
  return {'clienti': clienti, 'segnalatori': segnalatori, 'eliminati': eliminati.values.toList()};
}

/// Unisce i documenti di più dispositivi (il primo è di solito quello di questo telefono) e toglie quello che è stato
/// eliminato dopo la sua ultima modifica. Il risultato non dipende dall'ordine dei documenti.
Map<String, dynamic> unisciDocumenti(List<Map<String, dynamic>> documenti, {int? ora}) {
  var unito = <String, dynamic>{'clienti': <_Rec>[], 'segnalatori': <_Rec>[], 'eliminati': <_Rec>[]};
  for (final d in documenti) {
    unito = _unisciDue(unito, d);
  }
  final limite = (ora ?? adesso()) - durataEliminati;
  final eliminati = [
    for (final e in _lista(unito['eliminati']))
      if (_n(e['at']) >= limite && _s(e['id']).isNotEmpty) e
  ]..sort((x, y) => '${x['tipo']}:${x['id']}'.compareTo('${y['tipo']}:${y['id']}'));
  final quando = {for (final e in eliminati) '${e['tipo']}:${e['id']}': _n(e['at'])};
  bool vivo(String tipo, _Rec r) => (quando['$tipo:${_s(r['id'])}'] ?? -1) < _n(r['updatedAt']);

  final segnalatori = [
    for (final s in _lista(unito['segnalatori']))
      if (vivo('segnalatore', s)) s
  ]..sort((x, y) => _s(x['id']).compareTo(_s(y['id'])));
  final clienti = <_Rec>[];
  for (final c in _lista(unito['clienti'])) {
    if (!vivo('cliente', c)) continue;
    c['siti'] = [
      for (final s in _lista(c['siti']))
        if (vivo('sito', s))
          s
            ..['acconti'] = [
              for (final x in _lista(s['acconti']))
                if (vivo('acconto', x)) x
            ]
    ];
    clienti.add(c);
  }
  clienti.sort((x, y) => _s(x['id']).compareTo(_s(y['id'])));
  return {'clienti': clienti, 'segnalatori': segnalatori, 'eliminati': eliminati};
}

// ───────────────────────── regista ─────────────────────────

/// Avvia la sincronizzazione al momento giusto, una alla volta (come in tk-note e tk-clienti).
class Regista extends ChangeNotifier {
  Regista(this.lavoro);

  /// Il lavoro vero; null = non collegata.
  Future<void> Function()? lavoro;
  bool inCorso = false;
  String esito = '';
  Timer? _attesa;
  bool _ancora = false;

  bool get attiva => lavoro != null;

  /// Fra poco (dopo una modifica).
  void fraPoco() {
    if (lavoro == null) return;
    if (inCorso) {
      _ancora = true;
      return;
    }
    _attesa?.cancel();
    _attesa = Timer(const Duration(seconds: 3), subito);
  }

  Future<void> subito() async {
    final l = lavoro;
    if (l == null || inCorso) return;
    _attesa?.cancel();
    inCorso = true;
    _ancora = false;
    notifyListeners();
    try {
      await l();
      esito = 'Tutto OK';
    } on String catch (e) {
      esito = e;
    } catch (e) {
      debugPrint('Sincronizzazione: $e');
      esito = e is SocketException || e is TimeoutException
          ? 'Senza Internet: riprovo più tardi.'
          : 'Non riuscita: riprovo più tardi.';
    } finally {
      inCorso = false;
      notifyListeners();
    }
    if (_ancora) fraPoco();
  }

  bool get inAttesa => _attesa?.isActive ?? false;

  /// L'app va in secondo piano: quello che aspettava parte subito, prima che il telefono la fermi.
  void inUscita() {
    if (inAttesa || _ancora) subito().ignore();
  }

  void cambia(Future<void> Function()? nuovo) {
    lavoro = nuovo;
    esito = '';
    _attesa?.cancel();
    notifyListeners();
  }
}
