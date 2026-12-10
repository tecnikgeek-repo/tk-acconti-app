// Google Drive dell'utente: tk-acconti usa lo spazio riservato alle app (appDataFolder) o una cartella del Drive
// creata da tk-acconti. Progetto Google tutto suo (tk-acconti), separato da tk-note e tk-clienti: si leggono e si scrivono SOLO i file
// «acconti-dati-» e la propria scelta della cartella, mai gli altri file dell'utente o delle altre app.
import 'dart:convert';
import 'dart:io';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../app.dart';
import 'sincro_drive.dart';

const appDrive = 'tk-acconti';
const _permesso = ['https://www.googleapis.com/auth/drive.appdata'];
// in più, per la cartella scelta nel Drive: il permesso leggero vede solo i file e le cartelle create da tk-acconti
// (telefoni e computer, stesso progetto Google), mai gli altri file dell'utente
const _permessoCartella = [..._permesso, 'https://www.googleapis.com/auth/drive.file'];
const _tipoCartella = 'application/vnd.google-apps.folder';
// client «Web» del progetto tk-acconti (serve ad Android) e client iPhone di tk-acconti
const _web = '707814190533-00eojgv0bnv82tjepm2nln03j450o4sk.apps.googleusercontent.com';
const _iphone = '707814190533-27i6s5jd1vqr71qqd0tnkfp20vooci3q.apps.googleusercontent.com';

SincroAcconti sincroDrive(Directory temp, [Drive? d]) =>
    SincroAcconti(archivio, impostazioni, d ?? Drive.scelta(), impostazioni.dispositivo, temp);

/// Prima di ogni sincronizzazione: se su un altro dispositivo è stata scelta un'altra cartella, la si segue.
Future<void> seguiCartella() async {
  final c = await Drive().leggiScelta(appDrive);
  if (c != null && c.id != impostazioni.driveCartella) {
    await impostazioni.impostaDriveCartella(c.id, c.nome);
  }
}

/// Quello che il regista esegue quando Drive è collegato.
Future<void> sincronizzaDrive() async {
  await seguiCartella();
  final s = sincroDrive(await getTemporaryDirectory());
  final ancora = await s.esegui();
  await impostazioni.impostaEsitoDrive(
      DateTime.now().millisecondsSinceEpoch, s.altri, s.ultimoAltri?.millisecondsSinceEpoch ?? 0);
  if (impostazioni.driveAccount.isEmpty) {
    try {
      final a = await (s.nuvola as Drive).account();
      if (a.isNotEmpty) await impostazioni.impostaDriveAccount(a);
    } catch (_) {}
  }
  // modifiche fatte sul telefono mentre si sincronizzava: partono al giro dopo
  if (ancora) regista.fraPoco();
}

class AccessoGoogle {
  static Future<void>? _pronto;

  static Future<void> _avvia() => _pronto ??= GoogleSignIn.instance
      .initialize(clientId: Platform.isIOS ? _iphone : null, serverClientId: Platform.isAndroid ? _web : null);

  /// Chiede l'accesso a Drive. Restituisce l'email, null se l'utente annulla.
  static Future<String?> collega() async {
    await _avvia();
    try {
      final utente = await GoogleSignIn.instance.authenticate(scopeHint: _permessoCartella);
      await utente.authorizationClient.authorizeScopes(_permessoCartella);
      return utente.email;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      rethrow;
    }
  }

  /// Chiede (una volta) il permesso per le cartelle create dalle app. Falso se l'utente annulla.
  static Future<bool> permessoCartella() async {
    await _avvia();
    try {
      if (Platform.isIOS) await GoogleSignIn.instance.attemptLightweightAuthentication();
      final c = GoogleSignIn.instance.authorizationClient;
      if (await c.authorizationForScopes(_permessoCartella) != null) return true;
      await c.authorizeScopes(_permessoCartella);
      return true;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return false;
      rethrow;
    }
  }

  static Future<void> scollega() async {
    await _avvia();
    await GoogleSignIn.instance.disconnect();
  }

  /// Chiave del momento, senza finestre. Lancia una frase se bisogna ricollegarsi.
  static Future<String> chiave({String? scaduta, bool cartella = false}) async {
    final permesso = cartella ? _permessoCartella : _permesso;
    await _avvia();
    final c = GoogleSignIn.instance.authorizationClient;
    if (scaduta != null) await c.clearAuthorizationToken(accessToken: scaduta);
    if (Platform.isIOS) await GoogleSignIn.instance.attemptLightweightAuthentication();
    var a = await c.authorizationForScopes(permesso);
    if (a == null && !Platform.isIOS) {
      // all'apertura l'account può non essere ancora pronto: lo si richiama senza finestre e si riprova
      try {
        await GoogleSignIn.instance.attemptLightweightAuthentication();
      } catch (_) {}
      a = await c.authorizationForScopes(permesso);
    }
    if (a == null) {
      throw cartella
          ? 'Ricollega Google Drive dalle Impostazioni: serve il permesso per la cartella scelta.'
          : 'Ricollega Google Drive dalle Impostazioni.';
    }
    return a.accessToken;
  }
}

/// Una cartella del Drive dell'utente creata da tk-acconti.
class CartellaDrive {
  CartellaDrive(this.id, this.nome);
  final String id, nome;
}

class Drive implements Nuvola {
  /// [cartella] = id della cartella scelta per i dati (null = lo spazio nascosto delle app);
  /// [perCartelle] = serve il permesso delle cartelle anche senza una cartella scelta (per sceglierla).
  Drive({this.cartella, this.perCartelle = false});

  /// Quella scelta nelle Impostazioni (la stessa su tutti i dispositivi, vedi [seguiCartella]).
  factory Drive.scelta() => Drive(cartella: impostazioni.driveCartella.isEmpty ? null : impostazioni.driveCartella);

  final String? cartella;
  final bool perCartelle;
  bool get _conCartella => perCartelle || cartella != null;
  final _c = http.Client();
  String? _chiave;
  static const _api = 'https://www.googleapis.com/drive/v3/files';
  static const _invio = 'https://www.googleapis.com/upload/drive/v3/files';

  /// Una richiesta; se la chiave è scaduta ne prende un'altra e riprova una volta.
  Future<http.StreamedResponse> _manda(http.BaseRequest Function() crea) async {
    for (var volta = 0;; volta++) {
      _chiave ??= await AccessoGoogle.chiave(cartella: _conCartella);
      final r = crea()..headers['Authorization'] = 'Bearer $_chiave';
      final s = await _c.send(r).timeout(const Duration(minutes: 5));
      if (s.statusCode < 300) return s;
      final testo = await s.stream.bytesToString();
      if (s.statusCode == 401 && volta == 0) {
        _chiave = await AccessoGoogle.chiave(scaduta: _chiave, cartella: _conCartella);
        continue;
      }
      if (testo.contains('storageQuotaExceeded')) throw 'Lo spazio su Google Drive è finito.';
      throw HttpException('Drive ${s.statusCode}');
    }
  }

  /// L'email dell'account Google a cui appartiene lo spazio.
  Future<String> account() async {
    final j = jsonDecode(await (await _manda(() => http.Request(
            'GET', Uri.parse('https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)'))))
        .stream
        .bytesToString()) as Map;
    return '${(j['user'] as Map?)?['emailAddress'] ?? ''}';
  }

  Future<List<FileNuvola>> _cerca(String spazio, String q) async {
    final out = <FileNuvola>[];
    String? pagina;
    do {
      final u = Uri.parse(_api).replace(queryParameters: {
        'spaces': spazio,
        'pageSize': '1000',
        'q': q,
        'fields': 'nextPageToken,files(id,name,modifiedTime)',
        'pageToken': ?pagina,
      });
      final j = jsonDecode(await (await _manda(() => http.Request('GET', u))).stream.bytesToString()) as Map;
      for (final f in j['files'] as List) {
        out.add(FileNuvola(f['id'] as String, f['name'] as String, DateTime.parse(f['modifiedTime'] as String)));
      }
      pagina = j['nextPageToken'] as String?;
    } while (pagina != null);
    return out;
  }

  @override
  Future<List<FileNuvola>> elenco() async => (await _cerca(
          cartella == null ? 'appDataFolder' : 'drive',
          "name contains '$prefissoFile'${cartella == null ? '' : " and '$cartella' in parents and trashed = false"}"))
      .where((f) => f.nome.startsWith(prefissoFile))
      .toList();

  @override
  Future<String> leggiTesto(FileNuvola f) async =>
      utf8.decode(await (await _manda(() => http.Request('GET', Uri.parse('$_api/${f.id}?alt=media')))).stream.toBytes());

  @override
  Future<void> carica(String nome, File f, {FileNuvola? esistente}) =>
      _carica(nome, f, esistente, cartella ?? 'appDataFolder');

  Future<void> _carica(String nome, File f, FileNuvola? esistente, String genitore) async {
    final peso = await f.length();
    final u = Uri.parse(
        esistente == null ? '$_invio?uploadType=resumable' : '$_invio/${esistente.id}?uploadType=resumable');
    final inizio = await _manda(() => http.Request(esistente == null ? 'POST' : 'PATCH', u)
      ..headers['Content-Type'] = 'application/json; charset=UTF-8'
      ..headers['X-Upload-Content-Length'] = '$peso'
      ..body = jsonEncode({
        'name': nome,
        if (esistente == null) 'parents': [genitore],
      }));
    final dove = inizio.headers['location'];
    if (dove == null) throw const HttpException('Drive: invio non iniziato');
    final s = await _manda(() {
      final r = http.StreamedRequest('PUT', Uri.parse(dove))..contentLength = peso;
      r.sink.addStream(f.openRead()).whenComplete(r.sink.close).ignore();
      return r;
    });
    await s.stream.drain<void>();
  }

  @override
  Future<void> elimina(FileNuvola f) async =>
      (await _manda(() => http.Request('DELETE', Uri.parse('$_api/${f.id}')))).stream.drain<void>();

  // ── la cartella dei dati nel Drive dell'utente ──

  /// Le cartelle create da tk-acconti (col permesso leggero si vedono solo quelle), per nome.
  Future<List<CartellaDrive>> cartelle() async {
    final out = <CartellaDrive>[];
    String? pagina;
    do {
      final u = Uri.parse(_api).replace(queryParameters: {
        'spaces': 'drive',
        'pageSize': '1000',
        'orderBy': 'name',
        'q': "mimeType = '$_tipoCartella' and trashed = false",
        'fields': 'nextPageToken,files(id,name)',
        'pageToken': ?pagina,
      });
      final j = jsonDecode(await (await _manda(() => http.Request('GET', u))).stream.bytesToString()) as Map;
      for (final f in j['files'] as List) {
        out.add(CartellaDrive(f['id'] as String, f['name'] as String));
      }
      pagina = j['nextPageToken'] as String?;
    } while (pagina != null);
    return out;
  }

  /// Una cartella nuova in «Il mio Drive».
  Future<CartellaDrive> creaCartella(String nome) async {
    final r = await _manda(() => http.Request('POST', Uri.parse('$_api?fields=id,name'))
      ..headers['Content-Type'] = 'application/json; charset=UTF-8'
      ..body = jsonEncode({'name': nome, 'mimeType': _tipoCartella}));
    final j = jsonDecode(await r.stream.bytesToString()) as Map;
    return CartellaDrive(j['id'] as String, j['name'] as String);
  }

  /// La cartella scelta per [app], scritta nello spazio delle app (`coppia-cartella-<app>.json`, stesso nome usato da
  /// tk-note e tk-clienti) così la trovano da soli tutti i suoi dispositivi, telefoni e computer.
  Future<CartellaDrive?> leggiScelta(String app) async {
    final f = (await _cerca('appDataFolder', "name = 'coppia-cartella-$app.json'")).firstOrNull;
    if (f == null) return null;
    try {
      final j = jsonDecode(await leggiTesto(f)) as Map;
      return CartellaDrive('${j['id'] ?? ''}', '${j['nome'] ?? ''}');
    } catch (_) {
      return null;
    }
  }

  Future<void> scriviScelta(String app, CartellaDrive c) async {
    final nome = 'coppia-cartella-$app.json';
    final f = (await _cerca('appDataFolder', "name = '$nome'")).firstOrNull;
    final t = File('${(await getTemporaryDirectory()).path}${Platform.pathSeparator}$nome');
    await t.writeAsString(
        jsonEncode({'formato': 1, 'id': c.id, 'nome': c.nome, 'quando': DateTime.now().millisecondsSinceEpoch}),
        flush: true);
    try {
      await _carica(nome, t, f, 'appDataFolder');
    } finally {
      if (t.existsSync()) await t.delete();
    }
  }
}
