import SwiftUI

/// Le poche cose che l'app non può sapere. Si dicono una volta sola: l'anno dopo restano.
struct SituazioneFiscaleView: View {
    let stato: StatoFisco
    @State private var s = DatiFiscali.Situazione()
    /// Le risposte salvate sono arrivate: prima di allora non c'è nulla da salvare.
    @State private var pronto = false

    var body: some View {
        let p = stato.prospetto
        Form {
            TestaElenco {
                Text("Dimmi solo ciò che ti riguarda. Ogni risposta serve a un conto preciso, e resta anche per gli anni dopo.").font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            Section {
                SiNo(domanda: "Abiti in affitto, con un contratto registrato a tuo nome?", valore: $s.inAffitto)
            } footer: { Text("L'affitto della casa dove abiti dà una detrazione fissa. Se guadagni poco ti viene pagata anche se non hai abbastanza imposta.").foregroundStyle(Tinta.secondario) }
            if s.inAffitto == true { affitto(p) }
            if s.mutuo != nil || p.gruppo(VoceSpeciale.mutuo) != nil { mutuo }
            if p.gruppo("universitaNonStatale") != nil { universita(p) }
            Section {
                SiNo(domanda: "Hai familiari a carico?", valore: $s.familiariACarico)
            } footer: { Text("Coniuge, figli o altri parenti con un reddito molto basso. Il calcolo non li comprende: se rispondi sì ti mostro quanto valgono le spese, non il risultato.").foregroundStyle(Tinta.secondario) }
            Section {
                SiNo(domanda: "Hai case, terreni o altri redditi oltre allo stipendio?", valore: $s.altriRedditi)
            } footer: { Text("Anche una partita IVA o un affitto che incassi. Il calcolo non li comprende.").foregroundStyle(Tinta.secondario) }
            Section {
                CampoNumero(titolo: "Regionale", unita: "%", valore: $s.aliquotaRegionale)
                CampoNumero(titolo: "Comunale", unita: "%", valore: $s.aliquotaComunale)
            } header: { Text("Addizionali") } footer: {
                Text("Facoltative. Sono le tasse di regione e comune: senza, le stimo dalla tua CU. Le aliquote sono sul sito del Dipartimento delle Finanze; se sono a scaglioni scrivi la più alta che ti riguarda.").foregroundStyle(Tinta.secondario)
            }
        }
        .menuLeggibili()
        .contentMargins(.top, 0, for: .scrollContent)
        .listSectionSpacing(.compact)
        .navigationTitle("La tua situazione")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { s = stato.prospetto.dati.situazione; pronto = true }
        .salvaConCalma(s) { if pronto, s != stato.prospetto.dati.situazione { stato.cambia { $0.situazione = s } } }
    }

    @ViewBuilder private func affitto(_ p: Prospetto) -> some View {
        let a = Binding(get: { s.affitto ?? .init() }, set: { s.affitto = $0 })
        Section {
            DataFacoltativa(titolo: "Inizio del contratto", data: a.dal)
            DataFacoltativa(titolo: "Fine, se è già finito", data: a.al)
            CampoNumero(titolo: "Canone di un anno", unita: "€", valore: a.canone)
            if a.wrappedValue.canone == nil, let c = p.affitto?.canone, c > 0 { Text("Dai pagamenti segnati risultano \(c.euroInteri) l'anno.").font(.footnote).foregroundStyle(Tinta.secondario) }
            if (a.wrappedValue.firmatari ?? 1) > 1 { Text("Scrivi il canone intero del contratto: la tua parte la calcolo io.").font(.footnote).foregroundStyle(Tinta.secondario) }
            SiNo(domanda: "È a canone concordato? È scritto nel contratto.", valore: a.concordato)
            Stepper("Quanti lo hanno firmato: \(a.wrappedValue.firmatari ?? 1)", value: Binding(get: { a.wrappedValue.firmatari ?? 1 }, set: { a.wrappedValue.firmatari = $0 }), in: 1...10)
        } header: { Text("Il contratto") } footer: { Text("Con un canone concordato, cioè fissato dagli accordi del comune, la detrazione è più alta. Se avete firmato in più persone si divide.").foregroundStyle(Tinta.secondario) }
        if let giovani = p.regole.affitto.lazy.compactMap(\.condizioni).first(where: { $0.etaMassima != nil }), let eta = giovani.etaMassima {
            Section {
                CampoAnno(titolo: "Il tuo anno di nascita", anno: $s.annoNascita)
                if let n = s.annoNascita, stato.anno - n <= eta {
                    if s.affitto?.dal?.anno == n + eta { SiNo(domanda: "Hai firmato prima di compiere \(eta) anni?", valore: a.primaDelCompleanno) }
                    SiNo(domanda: "È la casa dei tuoi genitori?", valore: a.casaDeiGenitori)
                }
            } footer: { Text("Se hai firmato prima dei \(eta) anni, per i primi \(giovani.primiAnni) anni di contratto la detrazione è molto più alta. Non vale per la casa dei tuoi genitori.").foregroundStyle(Tinta.secondario) }
        }
        Section {
            CampoAnno(titolo: "Anno in cui ti sei trasferito per lavoro", anno: a.trasferito)
        } footer: { Text("Solo se hai spostato la residenza in un'altra regione, ad almeno 100 km da dove abitavi.").foregroundStyle(Tinta.secondario) }
    }

    private var mutuo: some View {
        let m = Binding(get: { s.mutuo ?? .init() }, set: { s.mutuo = $0 })
        return Section {
            CampoAnno(titolo: "Anno del contratto", anno: m.annoContratto)
            CampoNumero(titolo: "Interessi pagati nel \(String(stato.anno))", unita: "€", valore: m.interessi)
        } header: { Text("Mutuo") } footer: { Text("Solo gli interessi, non la rata intera: la cifra è nella certificazione che la banca manda a inizio anno.").foregroundStyle(Tinta.secondario) }
    }

    private func universita(_ p: Prospetto) -> some View {
        let u = Binding(get: { s.universita ?? .init() }, set: { s.universita = $0 })
        let aree = ["medica": String(localized: "Medica"), "sanitaria": String(localized: "Sanitaria"), "scientificoTecnologica": String(localized: "Scientifica e tecnologica"),
                    "umanisticoSociale": String(localized: "Umanistica e sociale"), "postLaurea": String(localized: "Master o dottorato")]
        let zone = ["nord": String(localized: "Nord"), "centro": String(localized: "Centro"), "sudEIsole": String(localized: "Sud e isole")]
        return Section {
            Picker("Area del corso", selection: u.area) {
                Text("Scegli").tag(String?.none)
                ForEach(p.regole.universitaNonStataliMassimi.aree.keys.sorted(), id: \.self) { Text(aree[$0] ?? $0).tag(Optional($0)) }
            }
            Picker("Zona dell'ateneo", selection: u.zona) {
                Text("Scegli").tag(String?.none)
                ForEach(p.regole.universitaNonStataliMassimi.ordineZone, id: \.self) { Text(zone[$0] ?? $0).tag(Optional($0)) }
            }
        } header: { Text("Università privata") } footer: { Text("Il massimo che si può detrarre dipende dall'area e dalla zona. Uso quelli del \(String(p.regole.universitaNonStataliMassimi.anno)), gli ultimi pubblicati.").foregroundStyle(Tinta.secondario) }
    }
}

// MARK: - Campi

/// Una domanda con due risposte. Nessuna scelta = non ancora detto; toccando di nuovo si torna a "non detto".
struct SiNo: View {
    let domanda: LocalizedStringKey
    @Binding var valore: Bool?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { Text(domanda).frame(minWidth: 150, maxWidth: .infinity, alignment: .leading); risposte }
            VStack(alignment: .leading, spacing: 8) { Text(domanda); risposte }
        }
    }

    private var risposte: some View {
        HStack(spacing: 6) { risposta("Sì", true); risposta("No", false) }.fixedSize()
    }

    @ViewBuilder private func risposta(_ testo: LocalizedStringKey, _ r: Bool) -> some View {
        let b = Button(testo) { valore = valore == r ? nil : r }.buttonBorderShape(.capsule).accessibilityAddTraits(valore == r ? .isSelected : [])
        if valore == r { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
    }
}

/// Un numero facoltativo: vuoto = non detto.
struct CampoNumero: View {
    let titolo: LocalizedStringKey
    let unita: String
    @Binding var valore: Decimal?
    @State private var testo = ""
    @FocusState private var scrivo: Bool

    var body: some View {
        LabeledContent {
            HStack(spacing: 4) {
                TextField("scrivi", text: $testo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($scrivo).frame(minWidth: 70)
                Text(unita).foregroundStyle(Tinta.secondario)
            }
        } label: { Text(titolo) }
        .onAppear(perform: mostra)
        .onChange(of: valore) { if !scrivo { mostra() } }
        .onChange(of: testo) { if scrivo { valore = CertificazioneUnica.scritto(testo).flatMap { $0 > 0 ? $0 : nil } } }
        .onChange(of: scrivo) { if !scrivo { mostra() } }
    }
    private func mostra() { testo = valore.map { $0.double.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) } ?? "" }
}

struct CampoAnno: View {
    let titolo: LocalizedStringKey
    @Binding var anno: Int?
    @State private var testo = ""

    var body: some View {
        LabeledContent { TextField("scrivi", text: $testo).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 90) } label: { Text(titolo) }
            .onAppear { testo = anno.map(String.init) ?? "" }
            // un anno scritto a metà ("19") non è una risposta
            .onChange(of: testo) { anno = Int(testo).flatMap { (1900...Date().anno).contains($0) ? $0 : nil } }
    }
}

private struct DataFacoltativa: View {
    let titolo: LocalizedStringKey
    @Binding var data: Date?

    var body: some View {
        if let d = data {
            let scelta = DatePicker(titolo, selection: Binding(get: { d }, set: { data = $0 }), displayedComponents: .date).labelsHidden()
            let togli = Button("Togli", systemImage: "xmark.circle.fill") { data = nil }.labelStyle(.iconOnly).foregroundStyle(Tinta.secondario).buttonStyle(.borderless)
            ViewThatFits(in: .horizontal) {
                HStack { Text(titolo); Spacer(minLength: 8); scelta; togli }
                VStack(alignment: .leading) { Text(titolo); HStack { scelta; Spacer(minLength: 0); togli } }
            }
        } else {
            LabeledContent { Button("Scegli") { data = Date().inizioMese } } label: { Text(titolo) }
        }
    }
}
