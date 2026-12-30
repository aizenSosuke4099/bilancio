#!/usr/bin/env python3
"""I comandi rapidi già pronti, coi campi collegati: li fa installa.sh e l'app li offre in Altro › Automazioni.

    strumenti/comandi.py <identificativo dell'app> <team> <cartella>

iOS accetta solo un comando firmato, e `shortcuts sign` lo firma con l'iCloud di questo Mac. Dentro c'è l'identificativo dell'app di chi installa: per
questo nascono a ogni installazione e non stanno nel progetto. L'automazione la aggiunge l'utente: messa nel file (`WFWorkflowTriggers`) arriva spenta,
e iOS non sempre la lascia accendere. I campi la trovano lo stesso, perché cercano il tipo di automazione e non un blocco preciso. Senza rete o senza iCloud esce con 1, e nell'app restano i passi da fare a mano.
"""
import os, plistlib, subprocess, sys, tempfile, uuid

app, team, cartella = sys.argv[1:4]


def nuovo():
    return str(uuid.uuid4()).upper()


def azione(nome, **campi):
    return {"WFWorkflowActionIdentifier": f"{app}.{nome}", "WFWorkflowActionParameters": {
        "UUID": nuovo(), "AppIntentDescriptor": {"TeamIdentifier": team, "BundleIdentifier": app, "Name": "Bilancio", "AppIntentIdentifier": nome}, **campi}}


def dato(blocco, nome):
    """Ciò che passa il blocco dell'automazione, per esempio l'importo della transazione."""
    return {"Type": "TriggerOutput", "TriggerIdentifier": blocco, "Aggrandizements": [{"Type": "WFPropertyVariableAggrandizement", "PropertyName": nome}]}


def testo(blocco, nome):
    return {"WFSerializationType": "WFTextTokenString", "Value": {"string": "\ufffc", "attachmentsByRange": {"{0, 1}": dato(blocco, nome)}}}


WALLET, NOTIFICA = "WFWalletTransactionTrigger", "WFNotificationTrigger"
# il nome del file è quello dell'automazione nell'app (`Automazione`); i campi sono i parametri di `Comandi.swift`
comandi = {
    "wallet": azione("RegistraPagamento", importo={"WFSerializationType": "WFQuantityFieldValue", "Value": {"Unit": "EUR", "Magnitude": dato(WALLET, "Amount")}},
                     esercente=testo(WALLET, "Merchant"), carta=testo(WALLET, "Card or Pass")),
    "aggiorna": azione("AggiornaBilancio"),
    # il nome dell'app che manda l'avviso fa da nome della carta
    "notifica": azione("RegistraNotifica", titolo=testo(NOTIFICA, "Title"), sottotitolo=testo(NOTIFICA, "Subtitle"), corpo=testo(NOTIFICA, "Body"), carta=testo(NOTIFICA, "App")),
}

os.makedirs(cartella, exist_ok=True)
with tempfile.TemporaryDirectory() as t:
    for nome, fa in comandi.items():
        grezzo = os.path.join(t, nome + ".shortcut")
        with open(grezzo, "wb") as f:
            plistlib.dump({
                "WFWorkflowClientVersion": "5114.0.8.3", "WFWorkflowMinimumClientVersion": 900, "WFWorkflowMinimumClientVersionString": "900",
                "WFWorkflowIcon": {"WFWorkflowIconStartColor": 463140863, "WFWorkflowIconGlyphNumber": 59511}, "WFWorkflowImportQuestions": [], "WFWorkflowTypes": [],
                "WFWorkflowHasOutputFallback": False, "WFWorkflowHasShortcutInputVariables": False, "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
                "WFWorkflowActions": [fa],
            }, f, fmt=plistlib.FMT_BINARY)
        firmato = os.path.join(cartella, nome + ".shortcut")
        for _ in range(3):   # ogni tanto dice che è andata bene e il file non c'è
            try:
                subprocess.run(["shortcuts", "sign", "--mode", "anyone", "--input", grezzo, "--output", firmato], timeout=60, capture_output=True)
            except (OSError, subprocess.SubprocessError):
                break
            if os.path.exists(firmato):
                break
        if not os.path.exists(firmato):
            sys.exit(1)
