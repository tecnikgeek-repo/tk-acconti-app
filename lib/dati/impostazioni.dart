// Impostazioni di tk-acconti: Google Drive, PIN, impronta.
// Al primo avvio dopo l'aggiornamento dalla versione Kotlin recupera PIN e impronta
// (DataStore «tk_acconti_sicurezza»), così non si deve reinserire niente.
// Dalla 2.3.0 la sincronizzazione col sito non c'è più: indirizzo e password salvati si cancellano.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'sincro_drive.dart';

class Impostazioni implements MemoriaSincro {
  Impostazioni._(this._p, this._sicuro);

  final SharedPreferences _p;
  final FlutterSecureStorage _sicuro;

  String _pinHash = '';

  /// Vero se su questo telefono c'era la sincronizzazione col sito (tolta nella 2.3.0): si avvisa una volta.
  bool sitoTolto = false;

  static Future<Impostazioni> carica({FlutterSecureStorage? sicuro}) async {
    final i = Impostazioni._(await SharedPreferences.getInstance(), sicuro ?? const FlutterSecureStorage());
    if (!(i._p.getBool('migrato') ?? false)) await i._recuperaVecchie();
    await i._togliSito();
    i._pinHash = await i._sicuro.read(key: 'pin_hash') ?? '';
    return i;
  }

  bool get biometria => _p.getBool('biometria') ?? false;
  bool get haPin => _pinHash.isNotEmpty;

  /// La sincronizzazione col plugin del sito non c'è più: si cancellano indirizzo, password ed esito.
  Future<void> _togliSito() async {
    if (_p.getBool('sito_tolto') ?? false) return;
    sitoTolto = (_p.getString('sito') ?? '').isNotEmpty;
    for (final k in ['sito', 'sync_ultima', 'sync_esito']) {
      await _p.remove(k);
    }
    try {
      await _sicuro.delete(key: 'password_sito');
    } catch (_) {}
    await _p.setBool('sito_tolto', true);
  }

  void avvisoSitoVisto() => sitoTolto = false;

  // ───────────────────────── Google Drive ─────────────────────────

  /// Nome di questo dispositivo nello spazio Google (a caso, creato la prima volta).
  String get dispositivo {
    var d = _p.getString('dispositivo') ?? '';
    if (d.isEmpty) {
      final r = Random.secure();
      d = [for (var i = 0; i < 8; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
      _p.setString('dispositivo', d);
    }
    return d;
  }

  /// Email dell'account Google collegato.
  String get driveAccount => _p.getString('drive_account') ?? '';
  Future<void> impostaDriveAccount(String a) => _p.setString('drive_account', a);

  /// La cartella scelta nel Drive (id e nome); vuota = lo spazio nascosto riservato alle app.
  String get driveCartella => _p.getString('drive_cartella') ?? '';
  String get driveCartellaNome => _p.getString('drive_cartella_nome') ?? '';
  Future<void> impostaDriveCartella(String id, String nome) async {
    await _p.setString('drive_cartella', id);
    await _p.setString('drive_cartella_nome', nome);
    await salvaDriveLetti(const {}, ''); // nella cartella nuova si riscrive e si rilegge tutto
  }

  /// Vero = Google Drive collegato.
  bool get drive => _p.getBool('drive') ?? false;
  int get ultimaSync => _p.getInt('drive_ultima') ?? 0;
  int get altriDispositivi => _p.getInt('drive_altri') ?? 0;
  int get ultimoAltri => _p.getInt('drive_ultimo_altri') ?? 0;

  Future<void> impostaDrive(bool si, {String account = ''}) async {
    await _p.setBool('drive', si);
    await _p.setString('drive_account', si ? account : '');
    await salvaDriveLetti(const {}, '');
  }

  Future<void> impostaEsitoDrive(int ultima, int altri, int ultimoAltri) async {
    await _p.setInt('drive_ultima', ultima);
    await _p.setInt('drive_altri', altri);
    await _p.setInt('drive_ultimo_altri', ultimoAltri);
  }

  @override
  Map<String, int> get driveLetti {
    final t = _p.getString('drive_letti');
    if (t == null) return {};
    return {for (final e in (jsonDecode(t) as Map).entries) '${e.key}': (e.value as num).toInt()};
  }

  @override
  String get driveImpronta => _p.getString('drive_impronta') ?? '';

  @override
  Future<void> salvaDriveLetti(Map<String, int> letti, String impronta) async {
    await _p.setString('drive_letti', jsonEncode(letti));
    await _p.setString('drive_impronta', impronta);
  }

  // ── PIN: si salva solo l'impronta SHA-256, come prima (il vecchio PIN resta valido) ──

  static String _hash(String pin) => sha256.convert(utf8.encode(pin)).toString();

  bool verificaPin(String pin) => _pinHash.isNotEmpty && _hash(pin) == _pinHash;

  Future<void> salvaPin(String pin) async {
    _pinHash = _hash(pin);
    await _sicuro.write(key: 'pin_hash', value: _pinHash);
  }

  Future<void> rimuoviPin() async {
    _pinHash = '';
    await _sicuro.delete(key: 'pin_hash');
    await _p.setBool('biometria', false);
  }

  Future<void> impostaBiometria(bool si) => _p.setBool('biometria', si);

  // ── recupero dalla versione Kotlin ──

  Future<void> _recuperaVecchie() async {
    try {
      if (Platform.isAndroid) {
        final files = await getApplicationSupportDirectory(); // /data/user/0/<pacchetto>/files
        final pb = File('${files.path}/datastore/tk_acconti_sicurezza.preferences_pb');
        if (pb.existsSync()) {
          final v = leggiDataStore(pb.readAsBytesSync());
          final pin = v['pin_hash'];
          if (pin is String && pin.isNotEmpty) await _sicuro.write(key: 'pin_hash', value: pin);
          if (v['biometria_abilitata'] == true) await _p.setBool('biometria', true);
        }
      }
    } catch (_) {
      // se non si riesce a leggerle si reinseriscono a mano: i dati dei clienti sono nel database
    }
    await _p.setBool('migrato', true);
  }
}

/// Valori di un file SharedPreferences di Android (righe `string`, `long`, `int`, `boolean`).
Map<String, String> leggiSharedPreferencesXml(String xml) {
  String decodifica(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#10;', '\n')
      .replaceAll('&amp;', '&');
  final out = <String, String>{};
  for (final m in RegExp(r'<string name="([^"]*)">([\s\S]*?)</string>').allMatches(xml)) {
    out[decodifica(m.group(1)!)] = decodifica(m.group(2)!);
  }
  for (final m in RegExp(r'<(?:long|int|boolean|float) name="([^"]*)" value="([^"]*)"\s*/>').allMatches(xml)) {
    out[decodifica(m.group(1)!)] = m.group(2)!;
  }
  return out;
}

/// Legge un file Preferences DataStore (protobuf PreferenceMap): chiave → bool / numero / testo.
Map<String, Object?> leggiDataStore(Uint8List dati) {
  var i = 0;
  int varint(Uint8List b) {
    var risultato = 0, scorrimento = 0;
    while (true) {
      final x = b[i++];
      risultato |= (x & 0x7f) << scorrimento;
      if (x & 0x80 == 0) return risultato;
      scorrimento += 7;
    }
  }

  Uint8List pezzo(Uint8List b) {
    final n = varint(b);
    final r = Uint8List.sublistView(b, i, i + n);
    i += n;
    return r;
  }

  void salta(Uint8List b, int tipo) {
    if (tipo == 0) {
      varint(b);
    } else if (tipo == 1) {
      i += 8;
    } else if (tipo == 2) {
      pezzo(b);
    } else if (tipo == 5) {
      i += 4;
    }
  }

  final out = <String, Object?>{};
  while (i < dati.length) {
    final tag = varint(dati);
    if (tag >> 3 == 1 && tag & 7 == 2) {
      final voce = pezzo(dati);
      final salvato = i;
      i = 0;
      String? chiave;
      Object? valore;
      while (i < voce.length) {
        final t = varint(voce);
        if (t >> 3 == 1 && t & 7 == 2) {
          chiave = utf8.decode(pezzo(voce));
        } else if (t >> 3 == 2 && t & 7 == 2) {
          final v = pezzo(voce);
          final dopoValore = i;
          i = 0;
          while (i < v.length) {
            final tv = varint(v);
            final campo = tv >> 3;
            if (campo == 1 && tv & 7 == 0) {
              valore = varint(v) != 0;
            } else if ((campo == 3 || campo == 4) && tv & 7 == 0) {
              valore = varint(v);
            } else if (campo == 5 && tv & 7 == 2) {
              valore = utf8.decode(pezzo(v));
            } else {
              salta(v, tv & 7);
            }
          }
          i = dopoValore;
        } else {
          salta(voce, t & 7);
        }
      }
      i = salvato;
      if (chiave != null) out[chiave] = valore;
    } else {
      salta(dati, tag & 7);
    }
  }
  return out;
}
