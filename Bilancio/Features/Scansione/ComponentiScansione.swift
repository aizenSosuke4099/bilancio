import SwiftUI
import SwiftData
import VisionKit

// MARK: - Scontrini in un elenco

/// Uno scontrino in un elenco: se è da controllare, al posto dei dettagli dice perché.
struct RigaScontrinoElenco: View {
    let scontrino: Scontrino
    var conNegozio = true
    @Environment(\.modelContext) private var context
    @State private var dubbi: [Dubbio] = []

    private var daControllare: Bool { scontrino.statoRaw == Scontrino.daControllare }
    private var senzaTotale: Bool { dubbi.contains { $0 == .totale || $0 == .testo } }

    var body: some View {
        HStack(spacing: 12) {
            MiniaturaScansione(scontrino: scontrino)
            RigaConValore(valore: senzaTotale ? Text(verbatim: "?").accessibilityLabel("Totale non letto") : Text(scontrino.totale.valuta(scontrino.valuta))) {
                Text(conNegozio ? (scontrino.negozio.isEmpty ? String(localized: "Senza nome") : scontrino.negozio)
                     : scontrino.data.formatted(scontrino.data.anno == Date().anno ? Date.stile.weekday(.abbreviated).day().month(.wide) : Date.stile.day().month(.abbreviated).year()))
                if daControllare {
                    Label { Text(dubbi.first?.testo(scontrino.valuta) ?? String(localized: "Da controllare")) } icon: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Tinta.avviso)
                    }
                    .labelStyle(EtichettaStretta())
                    .font(.footnote).foregroundStyle(Tinta.secondario)
                } else {
                    Text(dettagli).font(.footnote).foregroundStyle(Tinta.secondario)
                }
            }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .task(id: scontrino.statoRaw) { dubbi = daControllare ? ScontrinoInRevisione.rivedi(scontrino, in: context).dubbi : [] }
    }

    private var dettagli: String {
        var parti = conNegozio ? [scontrino.data.giornoMese] : []
        if !scontrino.righe.isEmpty { parti.append(prodotti(scontrino.righe.count)) }
        return parti.joined(separator: " · ")
    }
}

/// Uno scontrino da controllare: si tocca per rivederlo, si scorre per eliminarlo (foto sbagliata, o doppia). Prima si chiede: la foto non sta
/// da nessun'altra parte.
struct RigaDaControllare: View {
    let scontrino: Scontrino
    let rivedi: () -> Void
    @Environment(\.modelContext) private var context
    @State private var chiedi = false

    var body: some View {
        Button(action: rivedi) { RigaScontrinoElenco(scontrino: scontrino) }
            .buttonStyle(.plain)
            .swipeActions { Button("Elimina", systemImage: "trash") { chiedi = true }.tint(.red) }
            .confirmationDialog("Eliminare lo scontrino?", isPresented: $chiedi, titleVisibility: .visible) {
                Button(chiedi && SalvataggioScansione.spesaNata(da: scontrino) != nil ? "Elimina scontrino e spesa" : "Elimina scontrino", role: .destructive) {
                    SalvataggioScansione.elimina(scontrino, conSpesa: true, in: context)
                    Contanti.aggiorna(in: context)
                    try? context.save()
                }
            } message: { Text("Si eliminano la foto e i prodotti.") }
    }
}

/// Testo a sinistra e valore a destra. Coi caratteri molto grandi il valore va sotto, se no al testo restano tre lettere.
struct RigaConValore<Testi: View>: View {
    let valore: Text
    @ViewBuilder var testi: Testi
    @Environment(\.dynamicTypeSize) private var caratteri

    var body: some View {
        let disposizione = caratteri.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        disposizione {
            VStack(alignment: .leading, spacing: 2) { testi }.frame(maxWidth: .infinity, alignment: .leading)
            valore.font(.callout.monospacedDigit()).fixedSize()
        }
    }
}

/// Sezione di un elenco: foto che si stanno leggendo, o che non si sono lette. Vuota se non ce ne sono.
struct StatoCodaScontrini: View {
    @Environment(\.modelContext) private var context
    private let coda = CodaScontrini.unica

    var body: some View {
        if coda.rimaste > 0 {
            Section {
                HStack(spacing: 14) {
                    if coda.inCorso { ProgressView() } else { Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(Tinta.avviso) }
                    VStack(alignment: .leading, spacing: 2) {
                        if coda.inCorso {
                            Text(coda.rimaste == 1 ? "Leggo una foto" : "Leggo \(coda.rimaste) foto")
                            Text("Il salvataggio è fatto: puoi continuare a usare l'app.").font(.footnote).foregroundStyle(Tinta.secondario)
                        } else {
                            Text(coda.rimaste == 1 ? "Una foto non si è letta" : "\(coda.rimaste) foto non si sono lette")
                            Text("Niente è perso: riprovo alla prossima apertura.").font(.footnote).foregroundStyle(Tinta.secondario)
                        }
                    }
                    if !coda.inCorso {
                        Spacer()
                        Button("Riprova") { Task { await coda.leggi(in: context, insisti: true) } }.buttonStyle(.bordered)
                    }
                }
                .frame(minHeight: 44)
            }
        }
    }
}

func prodotti(_ n: Int) -> String { n == 1 ? String(localized: "1 prodotto") : String(localized: "\(n) prodotti") }

/// Icona e testo vicini, per le note dentro una riga.
struct EtichettaStretta: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) { configuration.icon; configuration.title }
    }
}

extension Dubbio {
    /// Che cosa non torna, in una riga.
    func testo(_ valuta: String) -> String {
        switch self {
        case .testo: String(localized: "Nella foto non trovo testo")
        case .totale: String(localized: "Non ho letto il totale")
        case .righe: String(localized: "Non ho letto i prodotti")
        case .somma(let s): String(localized: "I prodotti fanno \(s.valuta(valuta))")
        case .data: String(localized: "La data non è sicura")
        case .negozio: String(localized: "Non ho letto il nome del negozio")
        case .doppione: String(localized: "Ne hai già uno uguale")
        case .pagato: String(localized: "Il pagamento non fa il totale")
        case .altri: String(localized: "Nella foto c'è più di uno scontrino")
        case .pagamento(let nome): String(localized: "Addebito uguale: \(nome)")
        }
    }

    /// Che cosa ha fatto l'app, e che cosa può fare l'utente.
    var spiegazione: String {
        switch self {
        case .testo: String(localized: "Puoi scrivere tu negozio e totale, oppure eliminarlo e rifare la foto.")
        case .totale: String(localized: "Ho messo la somma dei prodotti. Finché non lo controlli, questa spesa non conta.")
        case .righe: String(localized: "La spesa conta lo stesso. Se vuoi, aggiungi i prodotti a mano.")
        case .somma: String(localized: "La spesa conta col totale dello scontrino. Guarda se un prodotto ha il prezzo sbagliato.")
        case .data: String(localized: "Se non è giusta, correggila: serve a trovare l'addebito della banca.")
        case .negozio: String(localized: "Scrivilo una volta: per gli altri scontrini di questo negozio lo ricordo io.")
        case .doppione: String(localized: "Stesso negozio, stesso totale, stesso momento. Se è una copia, eliminala.")
        case .pagato: String(localized: "Guarda quanto hai pagato con la carta, in contanti o coi buoni pasto. Finché non lo controlli, questa spesa non conta.")
        case .altri: String(localized: "Ho letto solo il primo. Fotografa gli altri uno alla volta, poi salva questo.")
        case .pagamento: String(localized: "Ha la stessa cifra, ma dal nome non capisco se è questo negozio. Guarda qui sotto il pagamento.")
        }
    }
}

// MARK: - Righe dello scontrino (revisione e modifica)

/// Sezione di un Form con le righe modificabili.
struct SezioneRigheScansione: View {
    @Binding var righe: [RigaInRevisione]
    /// Vale per le righe che non ne hanno una loro.
    let categoria: Categoria?
    let valuta: String

    var body: some View {
        Section {
            ForEach($righe) { $r in
                NavigationLink { EditorRigaScansioneView(riga: $r, categoriaScontrino: categoria) } label: { RigaRevisioneScansione(riga: r, categoria: r.categoria ?? categoria, valuta: valuta) }
            }
            .onDelete { righe.remove(atOffsets: $0) }
            Button("Aggiungi un prodotto", systemImage: "plus") { righe.append(RigaInRevisione()) }
        } header: {
            HStack {
                Text("Prodotti")
                Spacer()
                Text(righe.reduce(0) { $0 + $1.totale }.valuta(valuta)).monospacedDigit()
            }
        }
    }
}

struct RigaRevisioneScansione: View {
    let riga: RigaInRevisione
    let categoria: Categoria?
    let valuta: String

    var body: some View {
        RigaConValore(valore: Text(riga.totale.valuta(valuta))) {
            Text(!riga.nomeProdotto.isEmpty ? riga.nomeProdotto : riga.testo.isEmpty ? String(localized: "Nuovo prodotto") : riga.testo)
            Text(dettaglioRiga(riga, categoria: categoria, valuta: valuta)).font(.footnote).foregroundStyle(Tinta.secondario)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Latticini e uova · 2 × 0,89 € · sconto 0,30 €". In farmacia al posto del reparto c'è che cos'è per il 730.
func dettaglioRiga(_ r: RigaInRevisione, categoria: Categoria?, valuta: String) -> String {
    let tipi = ["farmaco": String(localized: "Farmaco"), "dispositivo": String(localized: "Dispositivo medico"), "ticket": String(localized: "Ticket"), "parafarmaco": String(localized: "Parafarmaco")]
    var parti = [tipi[r.tipoFiscale] ?? (r.sottocategoria.isEmpty ? categoria?.nome ?? String(localized: "Senza categoria") : Tassonomia.mostra(r.sottocategoria))]
    // un numero con la virgola è un peso, o i litri di un distributore
    if r.quantita != 1 { parti.append("\(r.quantita.quote)\(r.quantita == r.quantita.rounded() || r.unita == "pz" ? "" : " " + r.unita) × \(r.prezzoUnitario.valuta(valuta))") }
    let sconto = (r.quantita * r.prezzoUnitario - abs(r.totale)).centesimi
    if sconto >= 0.02 { parti.append(String(localized: "sconto \(sconto.valuta(valuta))")) }
    return parti.joined(separator: " · ")
}

struct EditorRigaScansioneView: View {
    @Binding var riga: RigaInRevisione
    let categoriaScontrino: Categoria?

    private let numero = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...3))
    private let importo = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))

    var body: some View {
        Form {
            Section {
                TextField("Nome del prodotto", text: $riga.nomeProdotto, axis: .vertical).font(.headline)
                if !riga.testo.isEmpty { LabeledContent("Sullo scontrino", value: riga.testo) }
            } footer: {
                Text(riga.imparata ? "Nome e reparto vengono da una tua correzione." : "Se cambi qualcosa, vale anche per gli acquisti passati e futuri scritti allo stesso modo.").foregroundStyle(Tinta.secondario)
            }
            Section("Quanto") {
                LabeledContent("Quantità") { TextField("1", value: $riga.quantita, format: numero).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                LabeledContent("Prezzo") { TextField("0,00", value: $riga.prezzoUnitario, format: importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                LabeledContent("Pagato") { TextField("0,00", value: $riga.totale, format: importo).keyboardType(.decimalPad).multilineTextAlignment(.trailing).bold() }
            }
            Section {
                SceltaCategoriaScontrino(categoria: Binding(get: { riga.categoria }, set: { if $0?.persistentModelID != riga.categoria?.persistentModelID { riga.sottocategoria = "" }; riga.categoria = $0 }),
                                         sottocategoria: $riga.sottocategoria, nessuna: "Come tutto lo scontrino")
            }
            Section {
                Picker("Si vende a", selection: $riga.unita) {
                    Text("pezzi").tag("pz")
                    Text("chili").tag("kg")
                    Text("litri").tag("l")
                }
                if riga.unita != "pz" {
                    LabeledContent(riga.unita == "kg" ? "Chili per confezione" : "Litri per confezione") {
                        TextField("1", value: $riga.formato, format: numero).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                Text("Serve a confrontare il prezzo nel tempo anche quando cambia la confezione. Se è venduto a peso, scrivi 1.").foregroundStyle(Tinta.secondario)
            }
        }
        .menuLeggibili()
        .navigationTitle("Prodotto")
        .navigationBarTitleDisplayMode(.inline)
        // il totale segue quantità × prezzo, ma lo sconto letto dallo scontrino resta
        .onChange(of: riga.quantita) { prima, _ in ricalcola(listinoPrima: prima * riga.prezzoUnitario) }
        .onChange(of: riga.prezzoUnitario) { prima, _ in ricalcola(listinoPrima: riga.quantita * prima) }
    }

    private func ricalcola(listinoPrima: Double) {
        let sconto = max(0, listinoPrima - riga.totale)
        riga.totale = max(0, riga.quantita * riga.prezzoUnitario - sconto).centesimi
    }
}

/// Categoria e sottocategoria: due righe da mettere in una sezione di un Form.
struct SceltaCategoriaScontrino: View {
    @Binding var categoria: Categoria?
    @Binding var sottocategoria: String
    let nessuna: LocalizedStringKey
    @Query(filter: #Predicate<Categoria> { $0.tipoRaw == "spesa" }, sort: \Categoria.ordine) private var categorie: [Categoria]

    var body: some View {
        let voci = Tassonomia.voci(per: categoria)
        Picker("Categoria", selection: $categoria) {
            Text(nessuna).tag(Categoria?.none)
            ForEach(categorie) { c in Label { Text(c.nome) } icon: { IconaCategoria(categoria: c, dimensione: 26) }.tag(Optional(c)) }
        }
        .pickerStyle(.navigationLink)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }   // se no la linea parte dall'icona della categoria scelta
        if !voci.isEmpty {
            Picker("Sottocategoria", selection: $sottocategoria) {
                Text("Nessuna").tag("")
                ForEach(voci.contains(sottocategoria) || sottocategoria.isEmpty ? voci : voci + [sottocategoria], id: \.self) { Text(Tassonomia.mostra($0)).tag($0) }
            }
            .pickerStyle(.navigationLink)
        }
    }
}

// MARK: - Immagini

/// Miniatura della parte alta dello scontrino, dove c'è il nome.
struct MiniaturaScansione: View {
    let scontrino: Scontrino
    var larghezza: CGFloat = 40
    var altezza: CGFloat = 52
    @State private var immagine: CGImage?
    @Environment(\.displayScale) private var scala
    @Environment(\.modelContext) private var context
    private static let pronte = NSCache<NSString, CGImage>()

    var body: some View {
        ZStack(alignment: .top) {
            Color(.tertiarySystemFill)
            if let immagine {
                Image(decorative: immagine, scale: scala).resizable().scaledToFill().frame(width: larghezza, height: altezza, alignment: .top)
            } else {
                Image(systemName: "receipt").foregroundStyle(Tinta.secondario).frame(maxHeight: .infinity)
            }
        }
        .frame(width: larghezza, height: altezza)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
        .task(id: scontrino.statoRaw) {
            let id = scontrino.persistentModelID, chiave = "\(id) \(scontrino.statoRaw) \(larghezza)" as NSString
            immagine = Self.pronte.object(forKey: chiave)
            // un contesto a parte: in quello dell'app ogni foto vista resterebbe in memoria, e scorrendo l'archivio sarebbero centinaia di mega
            let aParte = ModelContext(context.container)
            guard immagine == nil, let foto = try? aParte.fetch(FetchDescriptor<Scontrino>(predicate: #Predicate { $0.persistentModelID == id })).first?.immagine else { return }
            immagine = await FotoScontrino.miniatura(foto, larghezza: Int(larghezza * scala))
            if let immagine { Self.pronte.setObject(immagine, forKey: chiave) }
        }
    }
}

/// Foto dello scontrino a schermo intero: larga quanto lo schermo, si scorre e si ingrandisce.
struct FotoSchermoInteroScansione: View {
    let immagine: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomImmagineScansione(immagine: immagine)
                .ignoresSafeArea(edges: .bottom)
                .background(Color.black)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Chiudi", systemImage: "xmark") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { ShareLink(item: Image(uiImage: immagine), preview: SharePreview("Scontrino", image: Image(uiImage: immagine))) }
                }
        }
        .preferredColorScheme(.dark)
    }
}

private struct ZoomImmagineScansione: UIViewRepresentable {
    let immagine: UIImage

    func makeUIView(context: Context) -> Vista { Vista(immagine) }
    func updateUIView(_ vista: Vista, context: Context) {}

    final class Vista: UIScrollView, UIScrollViewDelegate {
        private let foto: UIImageView
        private var misurata = CGSize.zero

        init(_ immagine: UIImage) {
            foto = UIImageView(image: immagine)
            super.init(frame: .zero)
            delegate = self
            showsHorizontalScrollIndicator = false
            foto.isAccessibilityElement = true
            foto.accessibilityLabel = String(localized: "Foto dello scontrino")
            addSubview(foto)
            let doppio = UITapGestureRecognizer(target: self, action: #selector(doppioTocco))
            doppio.numberOfTapsRequired = 2
            addGestureRecognizer(doppio)
        }
        required init?(coder: NSCoder) { fatalError("solo da codice") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != misurata, bounds.width > 0, let i = foto.image, i.size.width > 0 else { return }
            misurata = bounds.size
            // uno scontrino lungo intero sarebbe illeggibile: si parte largo quanto lo schermo e si scorre
            zoomScale = 1
            foto.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width * i.size.height / i.size.width)
            contentSize = foto.frame.size
            minimumZoomScale = min(1, bounds.height / foto.frame.height)
            maximumZoomScale = 4
            centra()
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { foto }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centra() }
        /// Uno scontrino più piccolo dello schermo sta al centro, non attaccato in alto.
        private func centra() {
            let alta = bounds.height - adjustedContentInset.top - adjustedContentInset.bottom
            foto.center = CGPoint(x: max(contentSize.width, bounds.width) / 2, y: max(contentSize.height, alta) / 2)
        }
        @objc private func doppioTocco(_ g: UITapGestureRecognizer) {
            if zoomScale > 1 { setZoomScale(1, animated: true) } else {
                let p = g.location(in: foto)
                zoom(to: CGRect(x: p.x - bounds.width / 5, y: p.y - bounds.height / 5, width: bounds.width / 2.5, height: bounds.height / 2.5), animated: true)
            }
        }
    }
}

// MARK: - Fotocamera documenti (VisionKit: scatta e ritaglia da sola)

struct FotocameraScansione: UIViewControllerRepresentable {
    var fatto: (VNDocumentCameraScan) -> Void
    var annullato: () -> Void
    var errore: (Error) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinatore { Coordinatore(self) }

    final class Coordinatore: NSObject, VNDocumentCameraViewControllerDelegate {
        let padre: FotocameraScansione
        init(_ padre: FotocameraScansione) { self.padre = padre }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) { padre.fatto(scan) }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { padre.annullato() }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { padre.errore(error) }
    }
}

extension VNDocumentCameraScan {
    /// Una foto in JPEG, dritta e a misura. Una alla volta: tenerle tutte aperte farebbe chiudere l'app dopo una decina di scontrini.
    func foto(_ i: Int) -> Data? {
        autoreleasepool {
            let pagina = imageOfPage(at: i), larga = pagina.size.width * pagina.scale, alta = pagina.size.height * pagina.scale
            let scala = min(1, CGFloat(FotoScontrino.larghezzaLettura) / max(larga, 1))
            return (pagina.preparingThumbnail(of: CGSize(width: larga * scala, height: alta * scala)) ?? pagina).jpegData(compressionQuality: 0.8)
        }
    }
}
