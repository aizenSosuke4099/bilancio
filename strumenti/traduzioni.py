#!/usr/bin/env python3
"""Allinea i cataloghi inglesi ai testi dell'app. xcodebuild non lo fa, e un testo senza traduzione resta in italiano senza dirlo.

    strumenti/traduzioni.py <cartella derivedData>                  dice cosa manca, cosa non serve più e i segnaposto diversi (uscita 1)
    strumenti/traduzioni.py <cartella derivedData> nuove.json ...   aggiunge o corregge le traduzioni {"testo italiano": "English text"} e toglie quelle vecchie

Prima si compila l'app: i testi li estrae il compilatore (file *.stringsdata nella cartella derivedData).
"""
import glob, json, os, re, sys

radice = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Bilancio") + "/"
estratti = {}
for f in glob.glob(sys.argv[1] + "/**/*.stringsdata", recursive=True):
    if "/Condividi.build/" in f:   # l'estensione ha il suo catalogo, di sette frasi
        continue
    for tabella, voci in json.load(open(f)).get("tables", {}).items():
        estratti.setdefault(tabella, set()).update(v["key"] for v in voci)
if not estratti.get("Localizable"):
    sys.exit("Nessun testo estratto: compila prima l'app con xcodebuild.")


def testi(x):
    if isinstance(x, str):
        yield x
    elif isinstance(x, (dict, list)):
        for v in x.values() if isinstance(x, dict) else x:
            yield from testi(v)


def leggi(nome):
    return open(radice + nome, encoding="utf-8").read()


# Testi che si leggono mentre l'app gira, e che il compilatore non può vedere.
# 1. Dal file delle regole del 730: nomi dei punti della CU, documenti, avvertenza; e le intestazioni della tabella (Regole730.tradotto)
regole = json.loads(leggi("Archivio/730-parametri.json"))
intestazioni = re.search(r"\[([^\]]+)\]\.map \{ testo\(Regole730\.tradotto", leggi("Features/Fisco/Promemoria730.swift"))[1]
a_mano = {"Localizable": {v[c] for parte in ("cu", "spese") for v in regole[parte] for c in ("nome", "documento") if v.get(c)}
          | set(testi(regole["avvertenza"])) | set(re.findall(r'"([^"]+)"', intestazioni))}
# 2. Categorie, sottocategorie, conto Contanti e operazioni della banca (DatiIniziali.localizzato)
tassonomia = leggi("Core/Tassonomia.swift")
a_mano["DatiIniziali"] = set(re.findall(r'"([^"]+)"', tassonomia[tassonomia.index("static let sottocategorie"):tassonomia.index("/// Sottocategorie da proporre")]))
a_mano["DatiIniziali"] |= set(re.findall(r'^        \("([^"]+)", [".]', leggi("Core/DatiIniziali.swift"), re.M))
a_mano["DatiIniziali"] |= {c[6] for r in leggi("Archivio/archivio-operazioni.txt").splitlines() if not r.startswith("#") and len(c := [x.strip() for x in r.split("|")]) > 6 and c[6]}

nuove = {}
for f in sys.argv[2:]:
    nuove.update(json.load(open(f)))
guai = 0


def guaio(testo):
    global guai
    guai += 1
    print(testo)


def segnaposti(s):
    return sorted(re.sub(r"\d+\$", "", x) for x in re.findall(r"%(?:\d+\$)?(?:lld|ld|d|@|\.\d+f|f|%)", s))


for tabella in ["Localizable", "DatiIniziali", "AppShortcuts", "InfoPlist"]:
    file = radice + tabella + ".xcstrings"
    if not os.path.exists(file):
        continue
    prima = open(file, encoding="utf-8").read()
    catalogo = json.loads(prima)
    voci, mie = catalogo["strings"], a_mano.get(tabella, set())
    servono = (estratti.get(tabella, set()) if tabella != "InfoPlist" else set(voci)) | mie
    servono.discard("")
    if nuove:
        for k in [k for k in voci if k not in servono]:
            del voci[k]
        chiavi = list(voci)
        for k in sorted(servono - set(voci)):
            if k in nuove:
                chiavi.insert(next((i for i, c in enumerate(chiavi) if c > k), len(chiavi)), k)
                voci[k] = {**({"extractionState": "manual"} if k in mie else {}), "localizations": {"en": {"stringUnit": {"state": "translated", "value": nuove[k]}}}}
        for k in voci.keys() & nuove.keys():   # anche le correzioni di un testo già tradotto
            voci[k].setdefault("localizations", {})["en"] = {"stringUnit": {"state": "translated", "value": nuove[k]}}
        catalogo["strings"] = {k: voci[k] for k in chiavi}   # senza riordinare: le differenze restano leggibili
        voci = catalogo["strings"]
        if catalogo != json.loads(prima):
            open(file, "w", encoding="utf-8").write(json.dumps(catalogo, ensure_ascii=False, indent=2, separators=(",", ": ")) + "\n")
    for k in sorted(servono):
        inglese = voci.get(k, {}).get("localizations", {}).get("en", {})
        if not inglese:
            guaio(f"{tabella}: senza inglese «{k}»")
        for v in testi({n: x for n, x in inglese.items()}):
            if v not in ("translated", "new", "needs_review") and segnaposti(v) != segnaposti(k):
                guaio(f"{tabella}: segnaposto diversi «{k}» → «{v}»")
    for k in sorted(set(voci) - servono):
        guaio(f"{tabella}: non serve più «{k}»")
    print(f"{tabella}: {len(servono)} testi")
print("TRADUZIONI A POSTO" if guai == 0 else f"{guai} cose da sistemare")
sys.exit(guai > 0)
