#!/usr/bin/env python3
"""I comandi rapidi già pronti, coi campi collegati: li fa installa.sh e l'app li offre in Altro › Automazioni.

    strumenti/comandi.py <identificativo dell'app> <team> <cartella> <deposito>

iOS accetta solo un comando firmato, e `shortcuts sign` lo firma con l'iCloud di questo Mac. Dentro c'è l'identificativo dell'app di chi installa: per
questo nascono a ogni installazione e non stanno nel progetto. L'automazione la aggiunge l'utente: messa nel file (`WFWorkflowTriggers`) arriva spenta,
e iOS non sempre la lascia accendere. I campi la trovano lo stesso, perché cercano il tipo di automazione e non un blocco preciso. Come aggiungerla è
scritto in una nota dentro il comando, dove serve. Il server di Apple ogni tanto risponde con un errore: i comandi firmati restano nel
deposito e si riusano finché non cambiano. Se ne manca qualcuno esce con 1, e per quello nell'app restano i passi da fare a mano.
"""
import hashlib, os, plistlib, shutil, subprocess, sys, tempfile, time, uuid

app, team, cartella, deposito = sys.argv[1:5]


def azione(nome, **campi):
    return {"WFWorkflowActionIdentifier": f"{app}.{nome}", "WFWorkflowActionParameters": {
        "UUID": str(uuid.uuid5(uuid.NAMESPACE_DNS, f"{app}.{nome}")).upper(), "AppIntentDescriptor": {"TeamIdentifier": team, "BundleIdentifier": app, "Name": "Bilancio", "AppIntentIdentifier": nome}, **campi}}


def dato(blocco, nome):
    """Ciò che passa il blocco dell'automazione, per esempio l'importo della transazione."""
    return {"Type": "TriggerOutput", "TriggerIdentifier": blocco, "Aggrandizements": [{"Type": "WFPropertyVariableAggrandizement", "PropertyName": nome}]}


def testo(blocco, nome):
    return {"WFSerializationType": "WFTextTokenString", "Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": dato(blocco, nome)}}}


WALLET, NOTIFICA = "WFWalletTransactionTrigger", "WFNotificationTrigger"
# il nome del file è quello dell'automazione nell'app (`Automazione`), con «-en» in inglese; i campi sono i parametri di `Comandi.swift`
azioni = {
    "wallet": azione("RegistraPagamento", importo=testo(WALLET, "Amount"), esercente=testo(WALLET, "Merchant"), carta=testo(WALLET, "Card or Pass")),
    "aggiorna": azione("AggiornaBilancio"),
    # il nome dell'app che manda l'avviso fa da nome della carta
    "notifica": azione("RegistraNotifica", titolo=testo(NOTIFICA, "Title"), sottotitolo=testo(NOTIFICA, "Subtitle"), corpo=testo(NOTIFICA, "Body"), carta=testo(NOTIFICA, "App")),
}
note = {
    "wallet": "MANCA SOLO DA DOVE PRENDERE I PAGAMENTI\n1. Tocca «Cerca» qui sotto, poi «Automazioni», e scegli «Wallet».\n2. Tocca il triangolo in basso a destra e scegli «Consenti».",
    "aggiorna": "MANCA SOLO QUANDO PARTIRE\n1. Tocca «Cerca» qui sotto, poi «Automazioni», e scegli «App».\n2. Nel blocco nuovo tocca «App» e scegli un'app che apri ogni giorno.\n"
                "3. Tocca il triangolo in basso a destra e scegli «Consenti».",
    "notifica": "MANCA SOLO DA DOVE PRENDERE GLI AVVISI\n1. Tocca «Cerca» qui sotto, poi «Automazioni», e scegli «Notifica».\n2. Nel blocco nuovo tocca «App» e scegli l'app della carta. "
                "Con «+» ne aggiungi altre.\n3. Tocca il triangolo in basso a destra e scegli «Consenti».",
    "wallet-en": "ONLY ONE THING IS MISSING: WHERE PAYMENTS COME FROM\n1. Tap “Search” below, then “Automations”, and choose “Wallet”.\n2. Tap the triangle at the bottom right and choose “Allow”.",
    "aggiorna-en": "ONLY ONE THING IS MISSING: WHEN TO RUN\n1. Tap “Search” below, then “Automations”, and choose “App”.\n2. In the new block, tap “App” and choose an app you open every day.\n"
                   "3. Tap the triangle at the bottom right and choose “Allow”.",
    "notifica-en": "ONLY ONE THING IS MISSING: WHERE ALERTS COME FROM\n1. Tap “Search” below, then “Automations”, and choose “Notification”.\n2. In the new block, tap “App” and choose your card's app. "
                   "Tap “+” to add more.\n3. Tap the triangle at the bottom right and choose “Allow”.",
}

os.makedirs(cartella, exist_ok=True)
os.makedirs(deposito, exist_ok=True)
firmati = {}
for nome, nota in note.items():
    grezzo = plistlib.dumps({
        "WFWorkflowClientVersion": "5114.0.8.3", "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
        "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511}, "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [],
        "WFWorkflowHasOutputFallback": False, "WFWorkflowHasShortcutInputVariables": False, "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
        "WFWorkflowActions": [{"WFWorkflowActionIdentifier": "is.workflow.actions.comment", "WFWorkflowActionParameters": {"WFCommentActionText": nota}}, azioni[nome.removesuffix("-en")]],
    }, fmt=plistlib.FMT_BINARY)
    firmati[nome] = (os.path.join(deposito, f"{nome}-{hashlib.sha256(grezzo).hexdigest()[:16]}.shortcut"), grezzo)

with tempfile.TemporaryDirectory() as t:
    for giro in range(3):
        for nome, (firmato, grezzo) in firmati.items():
            if os.path.exists(firmato):
                continue
            prima, dopo = os.path.join(t, "grezzo.shortcut"), os.path.join(t, "firmato.shortcut")
            with open(prima, "wb") as f:
                f.write(grezzo)
            try:
                subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", prima, "--output", dopo], timeout=40, capture_output=True)
                time.sleep(1)   # il file può comparire un attimo dopo
                os.replace(dopo, firmato)
            except (OSError, subprocess.SubprocessError):
                pass
        if all(os.path.exists(f) for f, _ in firmati.values()):
            break
for nome, (firmato, _) in firmati.items():
    if os.path.exists(firmato):
        shutil.copy(firmato, os.path.join(cartella, nome + ".shortcut"))
sys.exit(0 if all(os.path.exists(f) for f, _ in firmati.values()) else 1)
