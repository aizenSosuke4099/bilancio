import SwiftUI

/// Conti e investimenti all'estero: una domanda ciascuno, e la risposta spiegata con i suoi numeri.
struct EsteroFiscaleView: View {
    let stato: StatoFisco

    var body: some View {
        let p = stato.prospetto
        List {
            TestaElenco {
                Text("Chi vive in Italia dice al fisco che cosa tiene all'estero, nel quadro W. Non serve se la banca o la piattaforma trattiene già le imposte italiane al posto tuo.")
                    .font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            ForEach(p.estero) { rapporto($0, p) }
        }
        .overlay { if p.estero.isEmpty { ContentUnavailableView("Niente all'estero", systemImage: "globe", description: Text("Tra i conti e gli investimenti dell'app non ne vedo di stranieri.").foregroundStyle(Tinta.secondario)).sfondoPagina() } }
        .contentMargins(.top, 0, for: .scrollContent)
        .navigationTitle("All'estero")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { stato.aggiorna() }
    }

    private func rapporto(_ r: EsteroFiscale.Rapporto, _ p: Prospetto) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label { Text(titolo(r.esito)) } icon: { Image(systemName: icona(r.esito)).foregroundStyle(serve(r.esito) ? Tinta.avviso : Tinta.secondario) }.font(.headline)
                Text(spiegazione(r, p)).font(.subheadline).foregroundStyle(Tinta.secondario)
            }
            .fixedSize(horizontal: false, vertical: true)
            Picker("Trattiene le imposte italiane?", selection: Binding(get: { r.risposto ? r.sostituto : "?" }, set: { v in if v != "?" { rispondi(r, v) } })) {
                if !r.risposto { Text("Scegli").tag("?") }
                Text("Sì").tag("si")
                Text("No").tag("no")
                Text("Non so").tag("")
            }
            .menuLeggibili()
            if r.risposto, r.sostituto != "si" {
                Picker("Paese", selection: Binding(get: { r.paese }, set: { rispondi(r, r.sostituto, paese: $0) })) {
                    Text("Scegli").tag("")
                    ForEach(Self.paesi, id: \.codice) { Text($0.nome).tag($0.codice) }
                }
                .pickerStyle(.navigationLink)
                if r.conto != nil {
                    Stepper("La tua quota: \((r.quota * 100).quote)%", value: Binding(get: { r.quota * 100 }, set: { rispondi(r, r.sostituto, quota: $0 / 100) }), in: 10...100, step: 10)
                }
            }
        } header: { Text(r.nome) } footer: {
            if !r.risposto { Text("È scritto nel rendiconto fiscale: «regime amministrato» o «imposte trattenute» vuol dire sì, «regime dichiarativo» vuol dire no.").foregroundStyle(Tinta.secondario) }
        }
    }

    private static let paesi: [(codice: String, nome: String)] = Locale.Region.isoRegions.filter { $0.identifier.count == 2 && $0.identifier != "IT" && $0.subRegions.isEmpty }
        .map { ($0.identifier, EsteroFiscale.nomePaese($0.identifier)) }.sorted { $0.nome.localizedCompare($1.nome) == .orderedAscending }

    private func rispondi(_ r: EsteroFiscale.Rapporto, _ sostituto: String, paese: String? = nil, quota: Double? = nil) {
        EsteroFiscale.rispondi(r, sostituto: sostituto, paese: paese, quota: quota, in: stato.context)
        withAnimation { stato.aggiorna() }
    }

    private func serve(_ e: EsteroFiscale.Rapporto.Esito) -> Bool { if case .serve = e { true } else { false } }

    private func titolo(_ e: EsteroFiscale.Rapporto.Esito) -> String {
        switch e {
        case .nonServe: String(localized: "Il quadro W non serve")
        case .serve: String(localized: "Va nel quadro W")
        case .perOraNo: String(localized: "Per ora non serve")
        case .nonEscluso: String(localized: "Non posso escluderlo")
        case .daChiedere: String(localized: "Mi serve una risposta")
        }
    }

    private func icona(_ e: EsteroFiscale.Rapporto.Esito) -> String {
        switch e {
        case .nonServe, .perOraNo: "checkmark.circle"
        case .serve: "exclamationmark.circle"
        case .nonEscluso, .daChiedere: "questionmark.circle"
        }
    }

    private func spiegazione(_ r: EsteroFiscale.Rapporto, _ p: Prospetto) -> String {
        let e = p.regole.estero
        let saldi = r.saldi.map { String(localized: "Nel \(String(p.anno)) in media ci hai tenuto \($0.media.euroTondo), al massimo \($0.massimo.euroTondo).") + " " } ?? ""
        let circa = r.conto.map { $0.valuta != "EUR" } == true ? " " + String(localized: "Le cifre sono al cambio di oggi: nel modello va quello dell'Agenzia.") : ""
        switch r.esito {
        case .nonServe: return String(localized: "Hai detto che le imposte italiane le trattiene già chi lo gestisce.")
        case .daChiedere: return saldi + String(localized: "Se chi lo gestisce trattiene già le imposte italiane, non devi fare nulla.")
        case .nonEscluso:
            if r.sostituto != "no" { return saldi + String(localized: "Finché non sai chi paga le imposte non posso dirti che non serve. Chiedi il rendiconto fiscale alla banca o alla piattaforma.") }
            return saldi + String(localized: "Mi manca una parte dei movimenti dell'anno, quindi il massimo potrebbe essere stato più alto. Guarda se i conti esteri hanno superato \(e.monitoraggioContiOltre.euroInteri) in tutto.")
        case .perOraNo(let vicino):
            return saldi + (vicino ? String(localized: "Sei vicino ai \(e.monitoraggioContiOltre.euroInteri) in tutto: sopra, anche per un giorno solo, va dichiarato.")
                            : String(localized: "Si dichiara se i conti esteri superano \(e.monitoraggioContiOltre.euroInteri) in tutto, o se la media supera \(e.ivafeGiacenzaMediaOltre.euroInteri).")) + circa
        case .serve(let ivafe):
            var t = r.conto == nil ? String(localized: "Gli investimenti tenuti all'estero si dichiarano sempre, anche se piccoli o venduti durante l'anno.") : saldi + String(localized: "Le righe da copiare sono in «Rigo per rigo».")
            t += " " + (ivafe > 0 ? String(localized: "La tassa annua (IVAFE) è circa \(ivafe.euroInteri), da pagare con il modello F24.") : String(localized: "Senza tasse da pagare: è solo una comunicazione."))
            let redditi = EsteroFiscale.imposta(r, e)
            if redditi > 0 { t += " " + String(localized: "Su interessi e dividendi si paga anche il \(e.aliquotaRedditiCapitale.double.quote)%: circa \(redditi.euroInteri).") }
            if r.vendite { t += " " + String(localized: "Hai venduto qualcosa: guadagni e perdite vanno in quadri diversi e non si compensano sempre. Copiali dal rendiconto della piattaforma.") }
            return t + circa
        }
    }
}
