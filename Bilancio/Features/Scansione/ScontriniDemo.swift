#if DEBUG
import SwiftData
import SwiftUI
import UIKit

/// Scontrini di esempio con la loro foto, passati dal giro vero: per provare e fotografare le schermate.
enum ScontriniDemo {
    static func aggiungi(in context: ModelContext) {
        let oggi = Date()
        // le foto di quelli già creati dai dati di esempio: bastano gli ultimi
        var d = FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.data, order: .reverse)])
        d.fetchLimit = 15
        for s in (try? context.fetch(d)) ?? [] { s.immagine = foto(s.testoOCR) }
        // nomi e reparti come li mette la lettura vera
        for s in (try? context.fetch(FetchDescriptor<Scontrino>())) ?? [] {
            s.negozio = s.movimento?.titolo ?? s.negozio
            s.creatoIl = s.data
            for r in s.righe {
                r.sottocategoria = RepartiScontrino.trova(r.testo)?.reparto ?? ""
                r.prodotto?.sottocategoria = r.sottocategoria
            }
        }

        func scontrino(_ ore: Double, _ testo: String) {
            let data = oggi.addingTimeInterval(-ore * 3600)
            let s = Scontrino(negozio: "", data: data, totale: 0)
            s.statoRaw = Scontrino.daLeggere
            s.creatoIl = data
            s.testoOCR = testo.replacingOccurrences(of: "DATA", with: formatoData("dd-MM-yyyy HH:mm").string(from: data))
            s.immagine = foto(s.testoOCR)
            context.insert(s)
            SalvataggioScansione.salva(ScontrinoInRevisione(ParserScontrino.analizza(s.testoOCR), di: s, in: context), in: s, daUtente: false, context: context)
        }
        let testa = "DOCUMENTO COMMERCIALE\ndi vendita o prestazione\n"
        scontrino(60, "FARMACIA CENTRALE\nVIA ROMA 12\n20100 MILANO (MI)\nP.IVA 01234567897\n" + testa + "C.F. CLIENTE RSSMRA85T10A562S\nTACHIPIRINA 1000 16CPR\nFARMACO  5,50\nAIC 012745182\nTERMOMETRO DIGITALE  9,90\nDISPOSITIVO MEDICO CE\nCREMA MANI  7,00\nPARAFARMACO\nTOTALE COMPLESSIVO  22,40\nPAGAMENTO ELETTRONICO  22,40\nDATA")
        scontrino(26, "BAR SPORT\nP.IVA 09876543217\n" + testa + "2 CAFFE'  2,60\n1 CORNETTO CREMA  1,60\nTOTALE COMPLESSIVO  4,20\nPAGAMENTO CONTANTE  5,00\nRESTO  0,80\nDATA")
        // i buoni pasto non si leggono, la somma non torna, il totale non si legge
        scontrino(6, "GASTRONOMIA GAMMA\nVIA VERDI 8\n" + testa + "LASAGNE 1 PORZ  9,30\nARROSTO  8,00\nTOTALE COMPLESSIVO  17,30\nBUONI PASTO\nPAGAMENTO CONTANTE  1,30\nDATA")
        scontrino(5, "CONAD CITY\nCORSO ITALIA 8\nP.IVA 01111111116\n" + testa + "LATTE INT GRANAROLO 1L  1,29\nMOZZ S.LUCIA 125G  1,15\nBANANE  1,83\n0,735 kg x 2,49\nDET PIATTI NELSEN  1,95\nSPAGH BARILLA N5 500G  0,99\n2 X 0,89\nYOG BIANCO MULLER  1,78\nVINO ROSSO DOC  4,50\nTOTALE COMPLESSIVO  15,49\nPAGAMENTO ELETTRONICO  15,49\nDATA")
        scontrino(4, "PANIFICIO BIANCHI\nVIA VERDI 3\n" + testa + "PANE COMUNE  2,10\nFOCACCIA  3,40\nTDTALC\nDATA")
        try? context.save()   // le miniature si leggono dal database
    }

    /// Schermate che non hanno una `Destinazione`, per strumenti/fotografa.sh: revisione, revisione:Conad, riga, negozio:Lidl, foto, lettura.
    static func schermata(_ nome: String, in context: ModelContext) -> AnyView? {
        let parti = nome.split(separator: ":", maxSplits: 1).map(String.init)
        let tutti = (try? context.fetch(FetchDescriptor<Scontrino>(sortBy: [SortDescriptor(\.data, order: .reverse)]))) ?? []
        guard let s = parti.count > 1 ? tutti.first(where: { $0.negozio == parti[1] }) : tutti.first(where: { $0.statoRaw == "" && $0.righe.count > 5 }) else { return nil }
        switch parti[0] {
        case "revisione": return AnyView(NavigationStack { RevisioneScontrinoView(scontrino: s) })
        case "riga": return AnyView(NavigationStack { EditorRigaScansioneView(riga: .constant(ScontrinoInRevisione.rivedi(s, in: context).righe[1]), categoriaScontrino: s.movimento?.categoria) })
        case "negozio": return AnyView(NavigationStack { NegozioArchivioView(negozio: s.negozio, ricerca: "").destinazioni() })
        case "foto": return s.immagine.flatMap(UIImage.init(data:)).map { AnyView(FotoSchermoInteroScansione(immagine: $0)) }
        case "lettura":
            CodaScontrini.aggiungi([foto("BAR SPORT\nCAFFE  1,20")!, foto("LIDL\nPANE  2,10")!], in: context)
            Task { await CodaScontrini.unica.leggi(in: context) { _ in try await Task.sleep(for: .seconds(60)); return [] } }
            return AnyView(ScansioneView())
        default: return nil
        }
    }

    /// Il testo stampato su carta termica.
    private static func foto(_ testo: String) -> Data? {
        let righe = testo.components(separatedBy: "\n"), passo = 38.0
        let misura = CGSize(width: 640, height: 120 + Double(righe.count) * passo), formato = UIGraphicsImageRendererFormat()
        formato.scale = 1
        return UIGraphicsImageRenderer(size: misura, format: formato).jpegData(withCompressionQuality: 0.6) { c in
            UIColor(white: 0.97, alpha: 1).setFill()
            c.fill(CGRect(origin: .zero, size: misura))
            for (i, r) in righe.enumerated() {
                let y = 60 + Double(i) * passo, colonne = r.components(separatedBy: "  ")
                let stile: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedSystemFont(ofSize: i == 0 ? 34 : 24, weight: i == 0 ? .bold : .regular), .foregroundColor: UIColor(white: 0.2, alpha: 1)]
                let sinistra = colonne[0] as NSString, destra = (colonne.count > 1 ? colonne.last! : "") as NSString
                if colonne.count > 1 { sinistra.draw(at: CGPoint(x: 40, y: y), withAttributes: stile) }
                else { sinistra.draw(at: CGPoint(x: (misura.width - sinistra.size(withAttributes: stile).width) / 2, y: y), withAttributes: stile) }
                destra.draw(at: CGPoint(x: misura.width - 40 - destra.size(withAttributes: stile).width, y: y), withAttributes: stile)
            }
        }
    }
}
#endif
