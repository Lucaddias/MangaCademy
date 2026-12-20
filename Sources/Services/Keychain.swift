import Foundation
import OSLog
import Security

/// Segredos da conta. Ficam só neste aparelho: não vão para o iCloud nem passam para outro
/// iPhone por um backup.
enum Keychain {
    // Identificador existente para que as sessões da conta continuem acessíveis.
    static let service = "com.lucadias.MihonReader.trackers"
    /// `AfterFirstUnlock` porque a sessão é lida também quando o iOS acorda o app em segundo plano
    /// com a tela bloqueada; com `WhenUnlocked` a conta pareceria desconectada.
    static let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    private static let log = Logger(subsystem: "com.lucadias.MihonReader", category: "keychain")

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
    }

    /// Grava (ou apaga, com `nil`). Atualiza no lugar, então o valor antigo só some quando o novo
    /// já está gravado. Devolve se deu certo.
    @discardableResult
    static func set(_ value: String?, for key: String) -> Bool {
        guard let value else {
            let status = SecItemDelete(query(key) as CFDictionary)
            return report(status, "apagar", accepting: errSecItemNotFound)
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: accessibility,
        ]
        var status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(key).merging(attributes) { $1 } as CFDictionary, nil)
            // Outra gravação criou o item no meio do caminho.
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
            }
        }
        return report(status, "gravar")
    }

    static func get(_ key: String) -> String? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data else {
            report(status, "ler", accepting: errSecItemNotFound)
            return nil
        }
        // Itens de versões antigas podiam ir para outro aparelho: muda só o atributo, no lugar.
        if item[kSecAttrAccessible as String] as? String != accessibility as String {
            let migrated = SecItemUpdate(query(key) as CFDictionary, [kSecAttrAccessible as String: accessibility] as CFDictionary)
            report(migrated, "migrar")
        }
        return String(data: data, encoding: .utf8)
    }

    /// Registra só a operação e o código; nunca a chave nem o valor.
    @discardableResult
    private static func report(_ status: OSStatus, _ operation: StaticString, accepting accepted: OSStatus = errSecSuccess) -> Bool {
        if status == errSecSuccess || status == accepted { return true }
        log.error("Falha ao \(operation.description, privacy: .public) no Keychain: \(status, privacy: .public)")
        return false
    }
}
