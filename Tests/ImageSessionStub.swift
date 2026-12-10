import Foundation
@testable import MihonReader

/// As imagens usam uma sessão própria (sem URLCache), que não consulta o `URLProtocol.registerClass`
/// global. Os testes de imagem instalam esta sessão única com todos os protocolos falsos
/// (cada um só atende suas URLs de teste), sem trocar de sessão no meio de outro teste.
enum ImageSessionStub {
    static let session = ImageDiskStore.makeSession(protocols: [
        PageResponse.self, ReaderFetchStubProtocol.self,
        CoverStubProtocol.self, ChunkedCoverProtocol.self, LeanFeedServer.self,
    ])

    static func install() {
        ImageDiskStore.session = session
    }
}
