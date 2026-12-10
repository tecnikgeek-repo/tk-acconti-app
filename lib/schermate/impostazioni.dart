// Impostazioni: blocco con PIN e impronta, Google Drive, backup JSON.
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app.dart';
import '../dati/drive.dart';
import '../dati/formati.dart';
import '../tema.dart';
import 'blocco.dart';
import 'cartella_drive.dart';

class SchermataImpostazioni extends StatefulWidget {
  const SchermataImpostazioni({super.key});

  @override
  State<SchermataImpostazioni> createState() => _SchermataImpostazioniState();
}

class _SchermataImpostazioniState extends State<SchermataImpostazioni> {
  bool _bioDisponibile = false;
  bool _driveOccupato = false;

  @override
  void initState() {
    super.initState();
    biometriaDisponibile().then((v) {
      if (mounted) setState(() => _bioDisponibile = v);
    });
  }

  Future<void> _impostaPin() async {
    final pin1 = TextEditingController(), pin2 = TextEditingController();
    String? errore;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, aggiorna) => AlertDialog(
          title: Text(impostazioni.haPin ? 'Cambia PIN' : 'Imposta PIN'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Align(
                alignment: Alignment.centerLeft,
                child: Text('Almeno 4 cifre.', style: TextStyle(color: grigio500, fontSize: 12.5))),
            const SizedBox(height: 10),
            for (final (c, et) in [(pin1, 'Nuovo PIN'), (pin2, 'Ripeti PIN')])
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: TextField(
                  controller: c,
                  obscureText: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(12)],
                  onChanged: (_) => aggiorna(() => errore = null),
                  decoration: InputDecoration(labelText: et),
                ),
              ),
            if (errore != null) Text(errore!, style: const TextStyle(color: rosso, fontSize: 12.5)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Annulla')),
            FilledButton(
              onPressed: () {
                if (pin1.text.length < 4) return aggiorna(() => errore = 'Il PIN deve avere almeno 4 cifre');
                if (pin1.text != pin2.text) return aggiorna(() => errore = 'I due PIN non coincidono');
                Navigator.pop(d, true);
              },
              child: const Text('Salva'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await impostazioni.salvaPin(pin1.text);
    if (!mounted) return;
    setState(() {});
    avviso(context, 'PIN impostato: verrà chiesto alla prossima apertura');
  }

  // ───────────────────────── Google Drive ─────────────────────────

  Future<void> _svuota(Drive d) async => sincroDrive(await getTemporaryDirectory(), d).svuota();

  Future<void> _esitoFinestra(String titolo, String testo) => showDialog<void>(
        context: context,
        builder: (d) => AlertDialog(
          title: Text(titolo),
          content: Text(testo),
          actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
        ),
      );

  Future<void> _collegaDrive() async {
    final si = await conferma(
        context,
        'Collegare Google Drive?',
        'Clienti, progetti, acconti e segnalatori vengono salvati in una cartella del tuo Google Drive che crei o '
            'scegli subito dopo, e restano uguali su tutti i telefoni e i computer collegati allo stesso account. '
            'tk-acconti non vede gli altri tuoi file.',
        si: 'Collega',
        pericolo: false);
    if (!si || !mounted) return;
    setState(() => _driveOccupato = true);
    try {
      final email = await AccessoGoogle.collega();
      if (email == null || !mounted) return;
      final scelta = await chiediCartellaAlCollegamento(context, app: appDrive);
      await impostazioni.impostaDrive(true, account: email);
      regista.cambia(sincronizzaDrive);
      await sincronizzaNellaCartella(appDrive, scelta, svuota: _svuota);
      if (mounted) {
        final ok = regista.esito == 'Tutto OK';
        await _esitoFinestra(
            ok ? 'Google Drive collegato' : 'Collegamento non completato',
            ok
                ? 'I dati sono al sicuro nella cartella «${nomeCartellaDrive()}» e arrivano anche sugli altri '
                    'dispositivi con $email.'
                : regista.esito);
      }
    } catch (e) {
      if (mounted) await _esitoFinestra('Collegamento non riuscito', fraseErrore('Non sono riuscito a collegare Google Drive.', e));
    } finally {
      if (mounted) setState(() => _driveOccupato = false);
    }
  }

  Future<void> _scollegaDrive({required bool cancella}) async {
    final ok = await conferma(
        context,
        cancella ? 'Cancellare i dati su Google Drive?' : 'Scollegare Google Drive?',
        cancella
            ? 'Quello che c\'è su questo telefono resta. Gli altri dispositivi collegati li caricheranno di nuovo: scollega prima quelli.'
            : 'I dati restano su questo telefono e su Google Drive, ma non si sincronizzano più.',
        si: cancella ? 'Cancella' : 'Scollega');
    if (!ok || !mounted) return;
    if (regista.inCorso) {
      avviso(context, 'Sto sincronizzando: riprova fra poco.');
      return;
    }
    setState(() => _driveOccupato = true);
    try {
      regista.cambia(null);
      if (cancella) await sincroDrive(await getTemporaryDirectory()).svuota();
      await AccessoGoogle.scollega();
      await impostazioni.impostaDrive(false);
      await impostazioni.impostaDriveCartella('', '');
      await impostazioni.impostaEsitoDrive(0, 0, 0);
      if (mounted) avviso(context, 'Google Drive scollegato');
    } catch (e) {
      regista.cambia(sincronizzaDrive);
      if (mounted) await _esitoFinestra('Non riuscito', fraseErrore('Non sono riuscito a scollegare Google Drive.', e));
    } finally {
      if (mounted) setState(() => _driveOccupato = false);
    }
  }

  Widget _riga(String etichetta, String valore) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(etichetta, style: const TextStyle(color: grigio500, fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(width: 12),
          Expanded(
              child: Text(valore,
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: navy, fontSize: 13, fontWeight: FontWeight.w800))),
        ]),
      );

  Widget _cardDrive() {
    final occupato = _driveOccupato || regista.inCorso;
    if (!impostazioni.drive) {
      return _card(Icons.cloud_rounded, 'Google Drive', [
        const Text(
            'Facoltativo. I tuoi dati uguali su tutti i telefoni e i computer, e al sicuro se cambi telefono: '
            'si sincronizzano da soli e per ogni cliente, progetto o acconto vale la modifica più recente. '
            "Senza Google Drive l'app funziona lo stesso e i dati restano sul telefono.",
            style: TextStyle(color: grigio500, fontSize: 13, height: 1.4)),
        const SizedBox(height: 12),
        BottoneTk(
            testo: _driveOccupato ? 'Collegamento in corso…' : 'Collega Google Drive',
            icona: Icons.cloud_rounded,
            onTap: _driveOccupato ? null : _collegaDrive),
      ]);
    }
    final altri = impostazioni.altriDispositivi;
    return _card(Icons.cloud_done_rounded, 'Google Drive', [
      const Text('Clienti, progetti, acconti e segnalatori si sincronizzano da soli.',
          style: TextStyle(color: grigio500, fontSize: 13, height: 1.4)),
      const SizedBox(height: 8),
      if (impostazioni.driveAccount.isNotEmpty) _riga('Account', impostazioni.driveAccount),
      _riga('Cartella', nomeCartellaDrive()),
      _riga('Stato', regista.inCorso ? 'Sto sincronizzando…' : (regista.esito.isEmpty ? '—' : regista.esito)),
      _riga('Ultima volta', impostazioni.ultimaSync > 0 ? dataOra(impostazioni.ultimaSync) : '—'),
      _riga(
          'Altri dispositivi',
          altri == 0
              ? 'nessuno: collega gli altri con la stessa email'
              : '$altri${impostazioni.ultimoAltri > 0 ? ', ultimo invio ${dataOra(impostazioni.ultimoAltri)}' : ''}'),
      const SizedBox(height: 10),
      if (regista.esito.startsWith('Ricollega')) ...[
        BottoneTk(testo: 'Ricollega Google Drive', icona: Icons.login_rounded, onTap: occupato ? null : _collegaDrive),
        const SizedBox(height: 8),
      ],
      BottoneTk(testo: 'Sincronizza adesso', icona: Icons.sync_rounded, onTap: occupato ? null : () => regista.subito()),
      const SizedBox(height: 8),
      BottoneTk(
          testo: 'Scegli la cartella',
          icona: Icons.folder_open_rounded,
          chiaro: true,
          onTap: occupato
              ? null
              : () async {
                  await scegliCartellaDrive(context, app: appDrive, svuota: _svuota);
                  if (mounted) setState(() {});
                }),
      const SizedBox(height: 8),
      BottoneTk(
          testo: 'Scollega Google Drive',
          icona: Icons.link_off_rounded,
          chiaro: true,
          onTap: occupato ? null : () => _scollegaDrive(cancella: false)),
      Center(
        child: TextButton(
          onPressed: occupato ? null : () => _scollegaDrive(cancella: true),
          child: const Text('Scollega e cancella i dati su Google Drive', style: TextStyle(color: rosso)),
        ),
      ),
    ]);
  }

  Future<void> _esporta() async {
    final json = Uint8List.fromList(utf8.encode(archivio.esportaBackup()));
    const nome = 'tk-acconti-backup.json';
    try {
      if (Platform.isAndroid) {
        final p = await FilePicker.saveFile(fileName: nome, bytes: json, mimeType: 'application/json');
        if (p != null && mounted) avviso(context, 'Backup esportato');
      } else {
        final f = File('${(await getTemporaryDirectory()).path}/$nome');
        await f.writeAsBytes(json);
        await SharePlus.instance.share(ShareParams(files: [XFile(f.path)], text: 'Backup di tk-acconti'));
      }
    } catch (e) {
      if (mounted) avviso(context, fraseErrore('Esportazione non riuscita.', e));
    }
  }

  Future<void> _importa() async {
    final f = await FilePicker.pickFile();
    if (f == null || !mounted) return;
    final si = await conferma(context, 'Importare il backup?',
        'Tutti i dati di questo telefono verranno sostituiti con quelli del file «${f.name}».',
        si: 'Importa');
    if (!si) return;
    try {
      final n = await archivio.importaBackup(utf8.decode(await f.readAsBytes(), allowMalformed: true));
      if (mounted) avviso(context, 'Importati $n clienti');
    } catch (e) {
      if (mounted) avviso(context, fraseErrore('Importazione non riuscita.', e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          TestataSemplice(titolo: 'Impostazioni', indietro: () => Navigator.pop(context)),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(14, 14, 14, 24 + MediaQuery.of(context).padding.bottom),
              children: [
                _card(Icons.lock_rounded, 'Sicurezza', [
                  Text(impostazioni.haPin ? 'Blocco con PIN attivo.' : "Nessun blocco: l'app si apre liberamente.",
                      style: const TextStyle(color: grigio500, fontSize: 13)),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(
                        child: BottoneTk(
                            testo: impostazioni.haPin ? 'Cambia PIN' : 'Imposta PIN', icona: Icons.pin_rounded, onTap: _impostaPin)),
                    if (impostazioni.haPin) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: BottoneTk(
                          testo: 'Rimuovi',
                          chiaro: true,
                          onTap: () async {
                            await impostazioni.rimuoviPin();
                            if (mounted) setState(() {});
                          },
                        ),
                      ),
                    ],
                  ]),
                  if (impostazioni.haPin && _bioDisponibile) ...[
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: accento,
                      title: const Text('Sblocco con impronta / volto',
                          style: TextStyle(color: navy, fontWeight: FontWeight.w700, fontSize: 14)),
                      subtitle: const Text('Più veloce del PIN'),
                      value: impostazioni.biometria,
                      onChanged: (v) async {
                        await impostazioni.impostaBiometria(v);
                        if (mounted) setState(() {});
                      },
                    ),
                  ],
                ]),
                const SizedBox(height: 12),
                ListenableBuilder(listenable: regista, builder: (context, _) => _cardDrive()),
                const SizedBox(height: 12),
                _card(Icons.save_rounded, 'Backup dei dati', [
                  const Text(
                      'Esporta un file JSON con tutti i dati. '
                      "L'importazione sostituisce i dati di questo telefono (legge anche i backup del vecchio plugin per WordPress).",
                      style: TextStyle(color: grigio500, fontSize: 13)),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: BottoneTk(testo: 'Esporta', icona: Icons.upload_rounded, onTap: _esporta)),
                    const SizedBox(width: 10),
                    Expanded(child: BottoneTk(testo: 'Importa', icona: Icons.download_rounded, chiaro: true, onTap: _importa)),
                  ]),
                ]),
              ],
            ),
          ),
        ]),
      );

  Widget _card(IconData icona, String titolo, List<Widget> figli) => CardTk(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(icona, color: accentoScuro, size: 20),
            const SizedBox(width: 8),
            Text(titolo, style: const TextStyle(color: navy, fontSize: 15.5, fontWeight: FontWeight.w800)),
          ]),
          const SizedBox(height: 6),
          ...figli,
        ]),
      );
}
