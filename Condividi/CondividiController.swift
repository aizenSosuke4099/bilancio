import Security
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// «Bilancio» nel foglio di condivisione. Molte app di banche condividono il PDF come dati e non come file, e per quelli iOS non propone «Apri con». Qui il
/// file non si legge: passa all'app (`Arrivi`), che lo mostra quando la si apre, dietro lo stesso blocco.
final class CondividiController: UIViewController {
    private static let tipi: [UTType] = [.pdf, .commaSeparatedText, .plainText]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        Task { await ricevi() }
    }

    private func ricevi() async {
        let allegati = ((extensionContext?.inputItems ?? []) as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var arrivati = 0
        for a in allegati.prefix(20) {
            guard let tipo = Self.tipi.first(where: { a.hasItemConformingToTypeIdentifier($0.identifier) }) else { continue }
            if await Self.prendi(a, tipo) { arrivati += 1 }
        }
        finito(arrivati)
    }

    private nonisolated static func prendi(_ a: NSItemProvider, _ tipo: UTType) async -> Bool {
        await withCheckedContinuation { esito in
            a.loadFileRepresentation(forTypeIdentifier: tipo.identifier) { url, _ in
                guard let url, let byte = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, byte > 0, byte < 15_000_000, let dati = try? Data(contentsOf: url) else { return esito.resume(returning: false) }
                esito.resume(returning: consegna(dati, nome: url.pathExtension.isEmpty ? url.lastPathComponent + "." + (tipo.preferredFilenameExtension ?? "pdf") : url.lastPathComponent))
            }
        }
    }

    /// A pezzi, perché il Portachiavi è fatto per cose piccole; `Arrivi`, nell'app, li rimette insieme. Senza dire il gruppo, vale l'unico dell'estensione
    /// (`Condividi.entitlements`).
    private nonisolated static func consegna(_ dati: Data, nome: String) -> Bool {
        let passo = 200_000, quanti = (dati.count + passo - 1) / passo, id = String(format: "%.0f-", Date().timeIntervalSince1970 * 1_000) + UUID().uuidString.prefix(8)
        func pezzo(_ n: Int) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "bilancio.arrivi", kSecAttrAccount: "\(id)|\(n)|\(quanti)|\(nome)"] }
        for n in 0..<quanti {
            let valori: [CFString: Any] = [kSecValueData: dati.subdata(in: n * passo..<min(dati.count, (n + 1) * passo)), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            guard SecItemAdd(pezzo(n).merging(valori) { $1 } as CFDictionary, nil) == errSecSuccess else {
                for m in 0..<n { SecItemDelete(pezzo(m) as CFDictionary) }
                return false
            }
        }
        return true
    }

    private func finito(_ quanti: Int) {
        var c = UIContentUnavailableConfiguration.empty()
        c.image = UIImage(systemName: quanti > 0 ? "tray.and.arrow.down.fill" : "exclamationmark.triangle")
        c.text = quanti == 0 ? String(localized: "Non riesco a prendere il file") : quanti == 1 ? String(localized: "File ricevuto") : String(localized: "\(quanti) file ricevuti")
        c.secondaryText = quanti == 0 ? String(localized: "Salvalo in File, poi in Bilancio apri Altro › Importa estratto conto.") : String(localized: "Apri Bilancio: te lo mostro subito, e decidi tu se importarlo.")
        c.button = .borderedProminent()
        c.button.title = String(localized: "Fatto")
        c.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.extensionContext?.completeRequest(returningItems: nil) }
        contentUnavailableConfiguration = c
        guard quanti > 0 else { return }
        // un tocco sull'avviso apre l'app: da qui iOS non lascia farlo. Senza nomi, si legge anche a telefono bloccato
        let avviso = UNMutableNotificationContent()
        (avviso.title, avviso.body) = (String(localized: "File ricevuto"), String(localized: "Tocca per vederlo e importarlo."))
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "bilancio.arrivo", content: avviso, trigger: nil))
    }
}
