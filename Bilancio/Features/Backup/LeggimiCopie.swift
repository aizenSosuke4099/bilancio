import Foundation

/// I due file in chiaro di una copia cifrata: come aprirla senza l'app, su qualsiasi computer.
nonisolated enum LeggimiCopie {
    static let testo = """
    BILANCIO – COPIA CIFRATA (formato 2)   ·   English below

    Questa cartella contiene tutti i dati dell'app Bilancio, cifrati. Si aprono solo con il codice di recupero (56 tra lettere e
    cifre) che l'app ti ha fatto salvare nel gestore di password. Senza il codice non li può leggere nessuno, nemmeno tu.

    Con l'app: Altro › Sicurezza e copie › Copia cifrata › Riparti da una copia, e scegli questa cartella.
    Con un computer: installa Python 3, apri un terminale in questa cartella e lancia   python3 decifra.py
    Lo script è uguale per tutti: è anche nel codice dell'app, https://github.com/aizenSosuke4099/bilancio. Se qualcun altro può
    scrivere in questa cartella, prendilo da lì.

    CONTENUTO
    dati/bilancio-AAAA-MM-GG-HHMMSS.enc   i dati di quel momento. Restano gli ultimi 8 file e il primo di ogni mese per un anno.
    foto/<impronta>.jpg.enc               le foto degli scontrini, una volta sola. Servono a tutti i file di "dati": non cancellarle.

    COME È FATTO UN FILE .enc
    "BIL2" (4 byte) | impronta del codice (8) | nonce (12) | testo cifrato | tag (16)
    Cifrario: AES-256-GCM. Dati autenticati: i primi 12 byte seguiti dal nome del file in UTF-8, con la cartella ("dati/bilancio-….enc").
    Codice: base 32 di Crockford (0-9 e A-Z senza I, L, O, U), 35 byte = 32 segreti + 3 di controllo, che sono i primi 3 byte di
    SHA-256("bilancio-codice" | i 32 segreti).
    Chiave: HKDF-SHA256 dei 32 byte segreti, senza sale, info = "bilancio-copia-2 chiave", 32 byte.
    Impronta: come la chiave, con info = "bilancio-copia-2 impronta", 8 byte.
    Dentro "dati": bilancio.json compresso con DEFLATE senza intestazione (RFC 1951; in Python zlib.decompress(x, -15)).

    COM'È FATTO bilancio.json
    JSON in UTF-8. Ogni elenco (conti, categorie, movimenti, ricorrenze, scontrini, righeScontrino, prodotti, regoleApprese, strumenti,
    operazioni, valutazioni, pianiPAC, allocazioniPAC, snapshotPatrimonio, connessioniBanca, profiliImport, obiettivi, dichiarazioni,
    importazioni) contiene oggetti con un "id"; i collegamenti usano quell'id (un movimento ha "conto": "conto-3").
    - Date in ISO 8601 (2027-01-15T17:30:00Z).
    - "importo" dei movimenti è in euro, con segno: negativo = uscita. Per i conti in valuta "importoOriginale" e "valutaOriginale".
    - "tipo" di un movimento: spesa, entrata, giroconto (tra conti propri, non conta nei totali), investimento.
    - "quotaAltri": quanto devono ridare gli altri di una spesa divisa; "rimborsoDi": la spesa rimborsata da un'entrata.
    - "foto" di uno scontrino: il nome del file in foto/, senza .enc. È l'impronta SHA-256 del contenuto.
    Non ci sono la chiave privata e l'Application ID di Enable Banking.

    ----

    BILANCIO – ENCRYPTED BACKUP (format 2)

    All the data of the Bilancio app, encrypted. It only opens with the recovery code (56 letters and digits) you saved in your
    password manager. Without the code nobody can read it.

    With the app: More › Security and backups › Encrypted backup › Start again from a backup, then choose this folder.
    With a computer: install Python 3, open a terminal in this folder and run   python3 decifra.py
    The script is also in the app's source code (link above): get it there if someone else can write to this folder.

    A .enc file is "BIL2" (4 bytes) | code fingerprint (8) | nonce (12) | ciphertext | tag (16), AES-256-GCM. Additional data: the
    first 12 bytes followed by the file name in UTF-8 with its folder ("dati/bilancio-….enc").
    Code: Crockford base 32, 35 bytes = 32 secret + 3 check bytes (first 3 bytes of SHA-256("bilancio-codice" | the 32 secret bytes)).
    Key: HKDF-SHA256 of the 32 secret bytes, no salt, info = "bilancio-copia-2 chiave", 32 bytes. Fingerprint: same, with
    info = "bilancio-copia-2 impronta", 8 bytes. "dati" files hold bilancio.json compressed with raw DEFLATE (RFC 1951).
    bilancio.json is UTF-8 JSON. Field names are Italian: conto = account, movimento = transaction, categoria = category, scontrino =
    receipt, riga = receipt line, strumento = investment, operazione = trade, ricorrenza = recurring payment. Amounts ("importo") are in
    euros and signed: negative = money out.
    """

    /// Provato davvero da strumenti/ProveSicurezza.swift, sui file prodotti dall'app.
    static let script = #"""
    #!/usr/bin/env python3
    """Apre una copia cifrata di Bilancio su qualsiasi computer. Serve solo Python 3, nient'altro da installare.
    Opens an encrypted Bilancio backup on any computer. It only needs Python 3, nothing else to install.

        python3 decifra.py            la copia più recente / the latest backup
        python3 decifra.py <file>     un'altra copia della cartella "dati" / another file of the "dati" folder

    Chiede il codice di recupero e scrive tutto IN CHIARO in "Bilancio-decifrato", nella tua cartella utente (non accanto alle
    copie: lì finirebbe su iCloud). Asks for the recovery code, writes everything UNENCRYPTED to "Bilancio-decifrato" in your home.
    """
    import os, sys
    # Solo i moduli di Python: un json.py lasciato in questa cartella da qualcun altro girerebbe al posto di quello vero, col codice in mano
    sys.path = [p for p in sys.path if os.path.realpath(p) != os.path.dirname(os.path.realpath(__file__))]
    import getpass, hashlib, hmac, json, pathlib, zlib

    QUI = pathlib.Path(__file__).resolve().parent
    LETTERE = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"


    def chiavi(codice):
        """Dal codice di recupero alla chiave AES-256 e all'impronta del codice: HKDF-SHA256 (RFC 5869) senza sale."""
        c = [LETTERE.index(x) for x in codice.upper().replace("O", "0").replace("I", "1").replace("L", "1") if x in LETTERE]
        if len(c) != 56:
            sys.exit("Il codice ha 56 tra lettere e cifre: qui ce ne sono %d." % len(c))
        n = 0
        for x in c:
            n = n << 5 | x
        b = n.to_bytes(35, "big")
        segreto, controllo = b[:32], b[32:]
        if hashlib.sha256(b"bilancio-codice" + segreto).digest()[:3] != controllo:
            sys.exit("C'è un errore di battitura nel codice.")
        prk = hmac.new(bytes(32), segreto, hashlib.sha256).digest()
        return [hmac.new(prk, b"bilancio-copia-2 " + uso + b"\x01", hashlib.sha256).digest() for uso in (b"chiave", b"impronta")]


    # ---- AES-256 (FIPS 197) in modalità GCM (NIST SP 800-38D)

    def ruota(x, n):
        return (x << n | x >> 32 - n) & 0xFFFFFFFF


    def tabelle():
        s, p, q = [0x63] * 256, 1, 1
        while True:
            p ^= p << 1 ^ (0x11B if p & 0x80 else 0)
            q ^= q << 1
            q ^= q << 2
            q = (q ^ q << 4) & 0xFF
            q ^= 0x09 if q & 0x80 else 0
            r = q * 0x101
            s[p] = (q ^ r >> 7 ^ r >> 6 ^ r >> 5 ^ r >> 4) & 0xFF ^ 0x63
            if p == 1:
                break
        t = [d << 24 | x << 16 | x << 8 | d ^ x for x in s for d in [x << 1 ^ (0x11B if x & 0x80 else 0)]]
        return s, t, [ruota(x, 24) for x in t], [ruota(x, 16) for x in t], [ruota(x, 8) for x in t]


    S, T0, T1, T2, T3 = tabelle()


    class GCM:
        def __init__(self, chiave):
            w, r = [int.from_bytes(chiave[i:i + 4], "big") for i in range(0, 32, 4)], 1
            for i in range(8, 60):
                x = ruota(w[-1], 8) if i % 8 == 0 else w[-1]
                if i % 4 == 0:
                    x = S[x >> 24] << 24 | S[x >> 16 & 255] << 16 | S[x >> 8 & 255] << 8 | S[x & 255]
                if i % 8 == 0:
                    x, r = x ^ r << 24, r << 1
                w.append(w[-8] ^ x)
            self.w = w
            h, base = int.from_bytes(self.blocco(0, 0, 0, 0), "big"), []
            for _ in range(128):
                base.append(h)
                h = h >> 1 ^ (0xE1 << 120 if h & 1 else 0)
            self.h = [[0] * 256 for _ in range(16)]
            for i in range(16):
                for b in range(1, 256):
                    alto = b.bit_length() - 1
                    self.h[i][b] = self.h[i][b ^ 1 << alto] ^ base[8 * i + 7 - alto]

        def blocco(self, a, b, c, d):
            w = self.w
            a, b, c, d = a ^ w[0], b ^ w[1], c ^ w[2], d ^ w[3]
            for i in range(4, 56, 4):
                a, b, c, d = (T0[a >> 24] ^ T1[b >> 16 & 255] ^ T2[c >> 8 & 255] ^ T3[d & 255] ^ w[i],
                              T0[b >> 24] ^ T1[c >> 16 & 255] ^ T2[d >> 8 & 255] ^ T3[a & 255] ^ w[i + 1],
                              T0[c >> 24] ^ T1[d >> 16 & 255] ^ T2[a >> 8 & 255] ^ T3[b & 255] ^ w[i + 2],
                              T0[d >> 24] ^ T1[a >> 16 & 255] ^ T2[b >> 8 & 255] ^ T3[c & 255] ^ w[i + 3])
            return b"".join((k ^ (S[x >> 24] << 24 | S[y >> 16 & 255] << 16 | S[z >> 8 & 255] << 8 | S[v & 255])).to_bytes(4, "big")
                            for k, x, y, z, v in ((w[56], a, b, c, d), (w[57], b, c, d, a), (w[58], c, d, a, b), (w[59], d, a, b, c)))

        def ghash(self, dati):
            y = 0
            for i in range(0, len(dati), 16):
                y ^= int.from_bytes(dati[i:i + 16], "big")
                z = 0
                for t, b in zip(self.h, y.to_bytes(16, "big")):
                    z ^= t[b]
                y = z
            return y

        def apri(self, nonce, dati, autenticati):
            """Il contenuto in chiaro, oppure None se il file è rovinato o ha cambiato nome."""
            cifrato, tag = dati[:-16], dati[-16:]
            n = [int.from_bytes(nonce[i:i + 4], "big") for i in (0, 4, 8)]
            misure = (len(autenticati) * 8 << 64 | len(cifrato) * 8).to_bytes(16, "big")
            somma = self.ghash(autenticati + bytes(-len(autenticati) % 16) + cifrato + bytes(-len(cifrato) % 16) + misure)
            if not hmac.compare_digest((somma ^ int.from_bytes(self.blocco(*n, 1), "big")).to_bytes(16, "big"), tag):
                return None
            flusso = b"".join(self.blocco(*n, i) for i in range(2, 2 + (len(cifrato) + 15) // 16))[:len(cifrato)]
            return (int.from_bytes(cifrato, "big") ^ int.from_bytes(flusso, "big")).to_bytes(len(cifrato), "big")


    # ---- La copia

    def main():
        copie = sorted(f.name for f in (QUI / "dati").glob("bilancio-*.enc") if set(f.stem[9:]) <= set("0123456789-"))
        if not copie:
            sys.exit("Qui non ci sono copie: lo script va lanciato dalla sua cartella, con «dati» e «foto» accanto.")
        nome = pathlib.Path(sys.argv[1]).name if len(sys.argv) > 1 else copie[-1]
        codice = getpass.getpass("Codice di recupero: ") if sys.stdin.isatty() else sys.stdin.readline()
        chiave, impronta = chiavi(codice)
        gcm, testa = GCM(chiave), b"BIL2" + impronta[:8]

        def apri(file):
            with open(QUI / file, "rb") as aperto:
                f = aperto.read(100_000_001)
            if len(f) > 100_000_000:   # i file di Bilancio sono molto più piccoli
                return None
            if f[:4] == testa[:4] and f[:12] != testa:
                sys.exit("Questa copia è stata cifrata con un altro codice.")
            return gcm.apri(f[12:24], f[24:], testa + file.encode())

        dati = apri("dati/" + nome)
        if dati is None:
            sys.exit("%s è rovinata: prova con un'altra della cartella «dati»." % nome)
        dati = zlib.decompress(dati, -15)
        uscita = pathlib.Path.home() / "Bilancio-decifrato"
        uscita.mkdir(mode=0o700, exist_ok=True)
        (uscita / "foto").mkdir(exist_ok=True)
        (uscita / "bilancio.json").write_bytes(dati)
        archivio = json.loads(dati)
        foto = sorted({pathlib.PurePath(s["foto"]).name for s in archivio["scontrini"] if s.get("foto")})
        perse = 0
        for i, f in enumerate(foto):
            print("\rFoto %d di %d" % (i + 1, len(foto)), end="", flush=True)
            try:
                contenuto = apri("foto/" + f + ".enc")
            except (OSError, SystemExit):   # manca, o è di un altro codice: le altre si aprono lo stesso
                contenuto = None
            if contenuto is None:
                perse += 1
            else:
                (uscita / "foto" / f).write_bytes(contenuto)
        print("\n%s: %d movimenti, %d foto (%d mancanti o rovinate)" % (nome, len(archivio["movimenti"]), len(foto) - perse, perse))
        print("In chiaro in %s: cancellala quando hai finito." % uscita)


    if __name__ == "__main__":
        main()
    """#
}
