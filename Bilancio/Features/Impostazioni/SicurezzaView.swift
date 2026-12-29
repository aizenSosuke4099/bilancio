import SwiftUI
import SwiftData

/// Dice a parole se i dati sono al sicuro. Ogni riga porta a ciò che la riguarda.
struct SicurezzaView: View {
    @Query(sort: \ConnessioneBanca.scadenza) private var connessioni: [ConnessioneBanca]
    @AppStorage("bloccoFaceID") private var blocco = true
    @Environment(\.dynamicTypeSize) private var carattere
    private let copia = CopiaAutomatica.unica
    @State private var locali: [URL] = []

    /// Com'è messo un punto: conta il testo, l'icona lo ripete.
    private struct Stato {
        var male = false
        let testo: String
    }

    var body: some View {
        let punti = [statoBlocco, statoCopia, statoLocali, statoFirma, statoBanche], problemi = punti.count { $0.male }
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label { Text(problemi == 0 ? "Tutto a posto" : problemi == 1 ? "Una cosa da sistemare" : "\(problemi) cose da sistemare") } icon: { segno(problemi > 0) }
                        .font(.title2.bold())
                    Text(copia.attiva ? "I dati stanno su questo iPhone, illeggibili a telefono bloccato, e in una copia che si apre solo col tuo codice."
                                      : "I dati stanno solo su questo iPhone, illeggibili a telefono bloccato.")
                        .font(.subheadline)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
            Section {
                NavigationLink { BloccoView() } label: { riga("Blocco", "faceid", punti[0]) }
                NavigationLink { CopiaView() } label: { riga("Copia cifrata", "lock.icloud", punti[1]) }
                NavigationLink { BackupView() } label: { riga("Copie sul telefono", "externaldrive", punti[2]) }
                NavigationLink { FirmaView() } label: { riga("Firma dell'app", "signature", punti[3]) }
                NavigationLink(value: Destinazione.banche) { riga("Banche collegate", "building.columns", punti[4]) }
            }
        }
        .navigationTitle("Sicurezza e copie")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { locali = Backup.elenco() }
    }

    private func riga(_ titolo: LocalizedStringKey, _ icona: String, _ s: Stato) -> some View {
        HStack(spacing: 12) {
            // coi caratteri molto grandi le icone ruberebbero lo spazio al testo: resta solo il segno, sopra
            if !carattere.isAccessibilitySize { Image(systemName: icona).font(.title3).foregroundStyle(.tint).frame(width: 30).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 2) {
                if carattere.isAccessibilitySize { segno(s.male) }
                Text(titolo).font(.headline)
                Text(s.testo).font(.subheadline)
            }
            Spacer(minLength: 0)
            if !carattere.isAccessibilitySize { segno(s.male) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func segno(_ male: Bool) -> some View {
        Image(systemName: male ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .foregroundStyle(male ? Tinta.avviso : Tinta.entrate)
            .accessibilityLabel(male ? Text("Da sistemare") : Text("A posto"))
    }

    // MARK: I punti

    private var statoBlocco: Stato {
        blocco ? Stato(testo: String(localized: "Face ID a ogni apertura")) : Stato(male: true, testo: String(localized: "Spento: chi ha in mano il telefono vede tutto"))
    }

    private var statoCopia: Stato {
        guard copia.attiva else { return Stato(male: true, testo: String(localized: "Spenta: se perdi l'iPhone perdi i dati")) }
        if let e = copia.errore { return Stato(male: true, testo: e) }
        guard let ultima = copia.ultima else { return Stato(testo: String(localized: "Accesa, la prima parte tra poco")) }
        return Stato(male: Date().timeIntervalSince(ultima) > 7 * 86_400, testo: String(localized: "Fatta \(ultima.daQuanto) in \(copia.cartella ?? "")"))
    }

    private var statoLocali: Stato {
        if let e = Backup.errore { return Stato(male: true, testo: e) }
        guard let ultima = locali.first.flatMap(Backup.data) else { return Stato(testo: String(localized: "La prima appena ci sono movimenti")) }
        return Stato(testo: String(localized: "L'ultima è stata fatta \(ultima.daQuanto)"))
    }

    private var statoFirma: Stato {
        guard let s = ScadenzaFirma.dataScadenza else { return Stato(testo: String(localized: "Senza scadenza")) }
        return Stato(male: !ScadenzaFirma.avvisi().isEmpty, testo: String(localized: "Vale fino a \(ScadenzaFirma.quando(s))"))
    }

    private var statoBanche: Stato {
        guard let prima = connessioni.first else { return Stato(testo: String(localized: "Nessuna, per ora")) }
        if prima.scadenza <= Date() { return Stato(male: true, testo: String(localized: "\(prima.banca): scaduta, i movimenti non arrivano")) }
        if let c = connessioni.first(where: { Sincronizzazione.ultimoErrore(per: $0) != nil }) { return Stato(male: true, testo: String(localized: "\(c.banca): l'ultimo aggiornamento non è riuscito")) }
        let entro = prima.scadenza.formatted(Date.stile.day().month(.wide))
        if Abbinamento.giorni(da: Date(), a: prima.scadenza) <= 7 { return Stato(male: true, testo: String(localized: "\(prima.banca): da rinnovare entro il \(entro)")) }
        return Stato(testo: connessioni.count == 1 ? String(localized: "Sola lettura, da rinnovare entro il \(entro)")
                                                   : String(localized: "\(connessioni.count) in sola lettura, la prima da rinnovare entro il \(entro)"))
    }
}

/// Il blocco con Face ID. Spegnerlo richiede Face ID: chi trova il telefono sbloccato non deve poterlo togliere.
struct BloccoView: View {
    @AppStorage("bloccoFaceID") private var blocco = true

    var body: some View {
        List {
            Section {
                Toggle("Blocco con Face ID", isOn: Binding(get: { blocco }, set: { nuovo in
                    Task { if await Autenticazione.chiedi(String(localized: "Cambia il blocco di Bilancio")) { blocco = nuovo } }
                }))
            } footer: {
                Text("Serve Face ID, o il codice dell'iPhone, a ogni apertura e a ogni ritorno. Nel selettore delle app e mentre lo schermo è registrato o condiviso i conti restano coperti.").foregroundStyle(Tinta.secondario)
            }
            Section {
                LabeledContent("File a telefono bloccato", value: Persistenza.eraProtetto == true ? String(localized: "illeggibili") : String(localized: "protetti dalla prossima chiusura"))
            } footer: {
                Text("Controllato all'avvio, prima di aprire i dati.").foregroundStyle(Tinta.secondario)
            }
            Section {
                Text("Lascia spento il «Richiedi Face ID» che iOS offre tenendo premuta l'icona: questo basta, e quello fermerebbe le automazioni di Comandi Rapidi.")
                    .font(.footnote)
            }
        }
        .navigationTitle("Blocco")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Fino a quando si apre l'app, e chi la rinnova.
struct FirmaView: View {
    var body: some View {
        List {
            Section {
                if let s = ScadenzaFirma.dataScadenza {
                    LabeledContent("Vale fino a", value: ScadenzaFirma.quando(s))
                    LabeledContent("Giorni che mancano", value: max(0, ScadenzaFirma.giorniMancanti(s)).formatted())
                } else {
                    Text("Questa copia dell'app non ha una scadenza.")
                }
            } footer: {
                Text("Apple dà 7 giorni alle app installate dal proprio Mac. Poi Bilancio non si apre finché non la rinnovi: i dati restano dove sono.").foregroundStyle(Tinta.secondario)
            }
            Section("Chi la rinnova") {
                Text("Il Mac, da solo: ci prova da tre giorni prima, quando è acceso e sulla stessa rete dell'iPhone. Si attiva una volta con strumenti/rinnovo-automatico.sh.")
                Text("Se non ci riesce ti avviso la sera prima: collega l'iPhone al Mac e lancia installa.sh.")
            }
        }
        .navigationTitle("Firma dell'app")
        .navigationBarTitleDisplayMode(.inline)
    }
}
