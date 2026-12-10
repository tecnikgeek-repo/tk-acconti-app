// Prove della sincronizzazione con Google Drive: due o tre «telefoni» (database veri in memoria) che si scambiano i
// file su un Drive finto, come farebbero con quello vero.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tkacconti/dati/archivio.dart';
import 'package:tkacconti/dati/database.dart';
import 'package:tkacconti/dati/modelli.dart';
import 'package:tkacconti/dati/sincro_drive.dart';

import 'dati_test.dart' show esempio;

final _cartella = Directory.systemTemp.createTempSync('tk-acconti-prove-');
var _contatore = 0;

/// Un telefono = un database tutto suo (quelli «in memoria» sarebbero lo stesso per tutti).
Future<Archivio> nuovo() async {
  final db = await apriDatabase(
      percorso: '${_cartella.path}${Platform.pathSeparator}db${_contatore++}.db', fabbrica: databaseFactoryFfiNoIsolate);
  final a = Archivio(db);
  await a.ricarica();
  return a;
}

class _DriveFinto implements Nuvola {
  final file = <String, (String, DateTime)>{};
  var _orologio = DateTime(2026, 12, 10);

  @override
  Future<List<FileNuvola>> elenco() async => [for (final e in file.entries) FileNuvola(e.key, e.key, e.value.$2)];

  @override
  Future<String> leggiTesto(FileNuvola f) async => file[f.id]!.$1;

  @override
  Future<void> carica(String nome, File f, {FileNuvola? esistente}) async {
    _orologio = _orologio.add(const Duration(seconds: 1));
    file[nome] = (await f.readAsString(), _orologio);
  }

  @override
  Future<void> elimina(FileNuvola f) async => file.remove(f.id);
}

class _Memoria implements MemoriaSincro {
  @override
  Map<String, int> driveLetti = {};
  @override
  String driveImpronta = '';
  @override
  Future<void> salvaDriveLetti(Map<String, int> letti, String impronta) async {
    driveLetti = letti;
    driveImpronta = impronta;
  }
}

class _Telefono {
  _Telefono(this.a, this.drive, this.nome);
  final Archivio a;
  final _DriveFinto drive;
  final String nome;
  final mem = _Memoria();

  Future<bool> sincronizza() =>
      SincroAcconti(a, mem, drive, nome, Directory.systemTemp).esegui();

  static Future<_Telefono> nuovo_(_DriveFinto d, String nome) async => _Telefono(await nuovo(), d, nome);
}

Future<void> pausa() => Future<void>.delayed(const Duration(milliseconds: 5));

void main() {
  sqfliteFfiInit();
  tearDownAll(() {
    try {
      _cartella.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('un telefono nuovo riceve tutto, poi le modifiche vanno e vengono', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno'), t2 = await _Telefono.nuovo_(d, 'due');
    await t1.a.applica(esempio(), adesso());
    await t1.sincronizza();
    expect(d.file.keys, ['${prefissoFile}uno.json']);
    final f = jsonDecode(d.file['${prefissoFile}uno.json']!.$1) as Map;
    expect(f['app'], 'tk-acconti');
    expect(f['formato'], 1);

    await t2.sincronizza();
    expect(t2.a.clienti.single.cliente.nome, 'Mario Rossi');
    expect(t2.a.clienti.single.incassato, 1500.5);
    expect(t2.a.segnalatori.single.segnalatore.nome, 'Luca Bianchi');
    expect(t2.a.clienti.single.progetti.single.progetto.presentatore, 'Luca Bianchi');

    // modifica sul secondo, acconto nuovo sul primo: alla fine sono uguali
    await pausa();
    await t2.a.salvaCliente(t2.a.clienti.single.cliente.copia(nome: 'Mario Rossi Srl'));
    final p1 = t1.a.clienti.single.progetti.single.progetto;
    await t1.a.salvaAcconto(Acconto(progettoId: p1.id, importo: 200, data: adesso(), note: 'saldo'));
    await t2.sincronizza();
    await t1.sincronizza();
    await t2.sincronizza();
    for (final t in [t1, t2]) {
      expect(t.a.clienti.single.cliente.nome, 'Mario Rossi Srl', reason: t.nome);
      expect(t.a.clienti.single.incassato, 1700.5, reason: t.nome);
    }
  });

  test('una cancellazione non ricompare dagli altri dispositivi', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno'), t2 = await _Telefono.nuovo_(d, 'due');
    await t1.a.applica(esempio(), adesso());
    await t1.sincronizza();
    await t2.sincronizza();
    await pausa();
    await t1.a.eliminaAcconto(t1.a.clienti.single.progetti.single.acconti.first);
    await t1.sincronizza();
    await t2.sincronizza(); // t2 aveva ancora l'acconto
    await t1.sincronizza();
    for (final t in [t1, t2]) {
      expect(t.a.clienti.single.progetti.single.acconti.length, 1, reason: t.nome);
    }
    // la traccia resta nel file di entrambi
    for (final n in ['uno', 'due']) {
      final dati = (jsonDecode(d.file['$prefissoFile$n.json']!.$1) as Map)['dati'] as Map;
      expect((dati['eliminati'] as List).length, 1, reason: n);
    }
    // eliminare il cliente toglie anche progetti e acconti sull'altro
    await pausa();
    await t2.a.eliminaCliente(t2.a.clienti.single.cliente);
    await t2.sincronizza();
    await t1.sincronizza();
    expect(t1.a.clienti, isEmpty);
    expect(await t1.a.db.query('acconti'), isEmpty);
  });

  test('modifica dopo la cancellazione: la scheda torna (vale la più recente)', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno'), t2 = await _Telefono.nuovo_(d, 'due');
    await t1.a.applica(esempio(), adesso());
    await t1.sincronizza();
    await t2.sincronizza();
    await pausa();
    await t1.a.eliminaSegnalatore(t1.a.segnalatori.single.segnalatore);
    await pausa();
    await t2.a.salvaSegnalatore(t2.a.segnalatori.single.segnalatore.copia(telefono: '3470000000'));
    await t1.sincronizza();
    await t2.sincronizza();
    await t1.sincronizza();
    for (final t in [t1, t2]) {
      expect(t.a.segnalatori.single.segnalatore.telefono, '3470000000', reason: t.nome);
    }
  });

  test('primo allineamento: stessi clienti nati su due telefoni diventano uno solo', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno'), t2 = await _Telefono.nuovo_(d, 'due');
    // due copie dello stesso backup importate separatamente: id tutti diversi
    final backup = await nuovo();
    await backup.applica(esempio(), adesso());
    await pausa();
    final json = backup.esportaBackup();
    await t1.a.importaBackup(json);
    await t2.a.importaBackup(json);
    // e su t2 un acconto in più
    final p2 = t2.a.clienti.single.progetti.single.progetto;
    await t2.a.salvaAcconto(Acconto(progettoId: p2.id, importo: 50, data: adesso(), note: ''));
    expect(t1.a.clienti.single.cliente.uid, isNot(t2.a.clienti.single.cliente.uid));
    await t1.sincronizza();
    await t2.sincronizza();
    await t1.sincronizza();
    for (final t in [t1, t2]) {
      expect(t.a.clienti.length, 1, reason: t.nome);
      expect(t.a.segnalatori.length, 1, reason: t.nome);
      final pc = t.a.clienti.single.progetti.single;
      expect(pc.acconti.length, 3, reason: t.nome);
      expect(pc.progetto.presentatore, 'Luca Bianchi', reason: t.nome);
    }
    expect(t1.a.clienti.single.cliente.uid, t2.a.clienti.single.cliente.uid);
    expect(t1.a.segnalatori.single.segnalatore.uid, t2.a.segnalatori.single.segnalatore.uid);
  });

  test('due clienti con lo stesso nome sullo stesso telefono restano due', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno'), t2 = await _Telefono.nuovo_(d, 'due');
    await t1.a.salvaCliente(Cliente(nome: 'Anna Verdi'));
    await t1.a.salvaCliente(Cliente(nome: 'Anna Verdi', telefono: '3331'));
    await t1.sincronizza();
    await t2.sincronizza();
    await t1.sincronizza();
    expect(t1.a.clienti.length, 2);
    expect(t2.a.clienti.length, 2);
  });

  test('tre telefoni: l\'unione non dipende dall\'ordine', () async {
    final d = _DriveFinto();
    final t = [for (final n in ['a', 'b', 'c']) await _Telefono.nuovo_(d, n)];
    await t[0].a.salvaCliente(Cliente(nome: 'Uno'));
    await t[1].a.salvaCliente(Cliente(nome: 'Due'));
    await t[2].a.salvaCliente(Cliente(nome: 'Tre'));
    for (var giro = 0; giro < 2; giro++) {
      for (final x in t) {
        await x.sincronizza();
      }
    }
    final nomi = [for (final x in t) (x.a.clienti.map((c) => c.cliente.nome).toList()..sort()).join(',')];
    expect(nomi.toSet(), {'Due,Tre,Uno'});

    final docs = [for (final x in t) x.a.documento(await x.a.tracce())];
    final uno = jsonEncode(unisciDocumenti([docs[0], docs[1], docs[2]]));
    final due = jsonEncode(unisciDocumenti([docs[2], docs[0], docs[1]]));
    expect(uno, due);
  });

  test('un dispositivo con una versione futura non viene toccato', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno');
    d.file['${prefissoFile}futuro.json'] = (jsonEncode({'app': 'tk-acconti', 'formato': 2, 'dati': {}}), DateTime(2026));
    expect(t1.sincronizza(), throwsA(contains('Aggiorna tk-acconti')));
  });

  test('senza novità non si riscrive il file', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno');
    await t1.a.applica(esempio(), adesso());
    await t1.sincronizza();
    final prima = d.file['${prefissoFile}uno.json']!.$2;
    await t1.sincronizza();
    expect(d.file['${prefissoFile}uno.json']!.$2, prima);
  });

  test('svuota toglie solo i file di tk-acconti', () async {
    final d = _DriveFinto();
    final t1 = await _Telefono.nuovo_(d, 'uno');
    await t1.sincronizza();
    d.file['clienti-dati-x.json'] = ('{}', DateTime(2026));
    await SincroAcconti(t1.a, t1.mem, _SoloAcconti(d), 'uno', Directory.systemTemp).svuota();
    expect(d.file.keys, ['clienti-dati-x.json']);
  });
}

/// Come il Drive vero: l'elenco mostra solo i file «acconti-dati-».
class _SoloAcconti implements Nuvola {
  _SoloAcconti(this.d);
  final _DriveFinto d;
  @override
  Future<List<FileNuvola>> elenco() async => [
        for (final f in await d.elenco())
          if (f.nome.startsWith(prefissoFile)) f
      ];
  @override
  Future<String> leggiTesto(FileNuvola f) => d.leggiTesto(f);
  @override
  Future<void> carica(String nome, File f, {FileNuvola? esistente}) => d.carica(nome, f, esistente: esistente);
  @override
  Future<void> elimina(FileNuvola f) => d.elimina(f);
}
