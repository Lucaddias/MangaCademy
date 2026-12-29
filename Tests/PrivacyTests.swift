import CoreSpotlight
import Foundation
import Security
import Testing
import UIKit
@testable import MihonReader

@Suite(.serialized)
struct KeychainTests {
    private func attributes(_ key: String) -> [String: Any]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service,
            kSecAttrAccount as String: key, kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    @Test func storesUpdatesAndDeletesOnThisDeviceOnly() {
        let key = "teste-\(UUID().uuidString)"
        defer { Keychain.set(nil, for: key) }
        #expect(Keychain.get(key) == nil)
        #expect(Keychain.set("um", for: key))
        #expect(Keychain.get(key) == "um")
        let created = attributes(key)?[kSecAttrCreationDate as String] as? Date
        #expect(attributes(key)?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        // Atualizado no lugar: é o mesmo item, não um apagado e recriado.
        #expect(Keychain.set("dois", for: key))
        #expect(Keychain.get(key) == "dois")
        #expect(attributes(key)?[kSecAttrCreationDate as String] as? Date == created)
        #expect(Keychain.set(nil, for: key))
        #expect(Keychain.get(key) == nil)
        #expect(Keychain.set(nil, for: key), "apagar o que não existe não é erro")
    }

    @Test(arguments: [true, false])
    func migratesItemsFromOlderVersions(byReading: Bool) {
        let key = "teste-\(UUID().uuidString)"
        defer { Keychain.set(nil, for: key) }
        let legacy: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Keychain.service, kSecAttrAccount as String: key,
            kSecValueData as String: Data("sessao".utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        #expect(SecItemAdd(legacy as CFDictionary, nil) == errSecSuccess)
        if byReading {
            #expect(Keychain.get(key) == "sessao")
        } else {
            #expect(Keychain.set("nova", for: key))
        }
        #expect(attributes(key)?[kSecAttrAccessible as String] as? String == Keychain.accessibility as String)
        #expect(Keychain.get(key) == (byReading ? "sessao" : "nova"))
    }
}

@MainActor
struct AppLockTests {
    private final class Clock { var now = ContinuousClock.now }
    private final class Auth {
        var requests: [@MainActor (Bool) -> Void] = []
    }

    private func makeLock(_ protection: AppLock.Protection) -> (AppLock, Clock, Auth) {
        let clock = Clock(), auth = Auth()
        return (AppLock(protection: { protection }, now: { clock.now }, evaluate: { auth.requests.append($0) }), clock, auth)
    }

    private func leave(_ lock: AppLock) { lock.willResignActive(); lock.didEnterBackground() }
    private func comeBack(_ lock: AppLock) { lock.willEnterForeground(); lock.didBecomeActive() }

    @Test func coversBeforeTheSnapshotAndLocksOnLeaving() {
        let (lock, _, auth) = makeLock(.init(lockEnabled: true))
        #expect(lock.locked)
        lock.didBecomeActive()
        #expect(auth.requests.count == 1)
        auth.requests[0](true)
        #expect(!lock.shieldVisible)

        var visibleWhenNotified: [Bool] = []
        lock.onChange = { visibleWhenNotified.append(lock.shieldVisible) }
        lock.willResignActive()
        #expect(lock.covered && !lock.locked)
        #expect(visibleWhenNotified == [true])
        lock.didEnterBackground()
        #expect(lock.locked)
        comeBack(lock)
        #expect(lock.locked && lock.shieldVisible)
        #expect(auth.requests.count == 2)
    }

    @Test func inactiveAloneOnlyCovers() {
        let (lock, _, auth) = makeLock(.init(lockEnabled: true))
        lock.didBecomeActive(); auth.requests[0](true)
        lock.willResignActive()
        lock.didBecomeActive()
        #expect(!lock.shieldVisible)
        #expect(auth.requests.count == 1)
    }

    @Test func respectsTheGracePeriod() {
        let (lock, clock, auth) = makeLock(.init(lockEnabled: true, lockAfterMinutes: 5))
        lock.didBecomeActive(); auth.requests[0](true)
        leave(lock)
        #expect(lock.shieldVisible)
        clock.now += .seconds(299)
        comeBack(lock)
        #expect(!lock.shieldVisible)
        leave(lock)
        clock.now += .seconds(300)
        // Já bloqueado antes de links e atalhos chegarem.
        lock.willEnterForeground()
        #expect(lock.locked)
    }

    @Test func cancellingDoesNotPromptInALoop() {
        let (lock, _, auth) = makeLock(.init(lockEnabled: true))
        lock.didBecomeActive()
        lock.willResignActive() // a folha do Face ID tira o foco do app
        auth.requests[0](false)
        lock.didBecomeActive()
        #expect(lock.locked)
        #expect(auth.requests.count == 1)
        lock.authenticate() // botão
        #expect(auth.requests.count == 2)
        auth.requests[1](true)
        #expect(!lock.locked)
    }

    @Test func hidingInSwitcherCoversWithoutLocking() {
        let (lock, _, auth) = makeLock(.init(hideInSwitcher: true))
        #expect(!lock.shieldVisible)
        leave(lock)
        #expect(lock.covered && !lock.locked)
        comeBack(lock)
        #expect(!lock.shieldVisible && auth.requests.isEmpty)
    }

    @Test func doesNothingWhenOff() {
        let (lock, _, auth) = makeLock(.init())
        leave(lock)
        #expect(!lock.shieldVisible)
        comeBack(lock)
        #expect(!lock.shieldVisible && auth.requests.isEmpty)
    }

    /// O leitor e as folhas são apresentados sobre a tela raiz: a proteção precisa de janela própria.
    @Test func shieldWindowStaysAbovePresentedScreens() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let (lock, _, auth) = makeLock(.init(lockEnabled: true))
        let shield = PrivacyShield(scene: scene, lock: lock)
        defer { lock.didBecomeActive() }
        #expect(!shield.window.isHidden)
        #expect(shield.window.windowLevel > .alert)
        #expect(shield.window.backgroundColor == .systemBackground)
        let content = try #require(scene.windows.first { $0.windowLevel == .normal })
        #expect(content.accessibilityElementsHidden)
        lock.didBecomeActive(); auth.requests[0](true)
        #expect(shield.window.isHidden)
        #expect(!content.accessibilityElementsHidden)
        lock.willResignActive()
        #expect(!shield.window.isHidden)
        // Além da deste teste, o app já criou a sua ao conectar a cena.
        #expect(scene.windows.contains { $0 !== shield.window && $0.windowLevel == shield.window.windowLevel })
    }

    // MARK: - Links

    @Test func deepLinksValidateSchemeAndWork() throws {
        func destination(_ text: String) throws -> AppLinks.Destination? { AppLinks.destination(for: try #require(URL(string: text))) }
        #expect(try destination("com.lucadias.mangacademy://ajustes") == .tab(.settings))
        #expect(try destination("MANGACADEMY://Historico") == .tab(.history))
        #expect(try destination("mangacademy://obra/ky-1:/manga/x") == .work(id: "ky-1:/manga/x"))
        // Decodificado uma vez só: o `%2F` faz parte do endereço na fonte.
        #expect(try destination("mangacademy://obra/ky-1%3A%2Fmanga%2Fa%252Fb%3Fp%3D1") == .work(id: "ky-1:/manga/a%2Fb?p=1"))
        #expect(try destination("mangacademy://obra/s:%2Fm%2F%E6%BC%AB%E7%94%BB") == .work(id: "s:/m/漫画"))
        let long = String(repeating: "a", count: 2_000)
        for text in [
            "https://example.com/obra/s:x", "com.lucadias.mangacademy://nexus?code=1", "mangacademy://obra/", "mangacademy://obra/semfonte",
            "mangacademy://obra/:x", "mangacademy://obra/s:", "mangacademy://obra/s%20x:/a", "mangacademy://obra/s:%2F..%2F..%2Fx",
            "mangacademy://obra/s:%0Ax", "mangacademy://obra/s:%00", "mangacademy://obra/s:\(long)", "mangacademy://user@ajustes",
        ] {
            #expect(try destination(text) == nil, "\(text.prefix(60))")
        }
    }

    // MARK: - Spotlight

    @MainActor private final class FakeIndex: SpotlightIndexing {
        var ids: Set<String> = []
        func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
            await Task.yield()
            if domainIdentifiers == [AppLinks.spotlightDomain] { ids = [] }
        }
        func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
            await Task.yield()
            ids.formUnion(items.map(\.uniqueIdentifier))
        }
    }

    @Test func spotlightIsEmptyWhileContentIsHidden() async {
        let index = FakeIndex()
        let spotlight = SpotlightLibrary(index: index)
        let manga = Manga(sourceId: "s", remoteUrl: "/a", title: "A", isFavorite: true)
        await spotlight.update([manga], hidden: false).value
        #expect(index.ids == ["s:/a"])
        // Ligar o bloqueio no meio de uma indexação ainda termina com a busca vazia.
        spotlight.update([manga], hidden: false)
        await spotlight.update([manga], hidden: true).value
        #expect(index.ids.isEmpty)
    }
}

extension ExtrasTests {
    @Test func linksWaitForTheUnlock() throws {
        let navigation = AppNavigation.shared
        navigation.tab = .browse
        navigation.pendingMangaId = nil
        var enabled = true
        let lock = AppLock(protection: { .init(lockEnabled: enabled) }, evaluate: { $0(true) })
        AppLinks.open(try #require(URL(string: "mangacademy://obra/s:/a")), lock: lock)
        #expect(navigation.tab == .browse && navigation.pendingMangaId == nil)
        AppLinks.openDeferred(lock: lock)
        #expect(navigation.tab == .browse)
        enabled = false
        lock.authenticate()
        AppLinks.openDeferred(lock: lock)
        #expect(navigation.tab == .library && navigation.pendingMangaId == "s:/a")
        #expect(AppLinks.deferred == nil)
        navigation.pendingMangaId = nil
    }
}
