import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DatabaseHTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// Cliente HTTP sem persistência local. A API e o servidor são a fonte dos dados.
public struct DatabaseServerClient {
    private let baseURL: URL
    private let session: URLSession

    /// Usa uma sessão efêmera sem cache em disco por padrão.
    public init(baseURL: URL) {
        self.baseURL = baseURL
        self.session = Self.makeEphemeralSession()
    }

    /// Permite injetar uma sessão em ambientes que precisem configurar transporte ou autenticação.
    public init(baseURL: URL, session: URLSession) {
        self.baseURL = baseURL
        self.session = session
    }

    public func request<Response: Decodable>(
        _ responseType: Response.Type,
        path: String,
        method: DatabaseHTTPMethod = .get,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:]
    ) async throws -> Response {
        let data = try await execute(
            path: path,
            method: method,
            queryItems: queryItems,
            headers: headers,
            body: nil
        )
        return try JSONDecoder().decode(responseType, from: data)
    }

    public func request<Body: Encodable, Response: Decodable>(
        _ responseType: Response.Type,
        path: String,
        method: DatabaseHTTPMethod = .post,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Body
    ) async throws -> Response {
        let encodedBody = try JSONEncoder().encode(body)
        let data = try await execute(
            path: path,
            method: method,
            queryItems: queryItems,
            headers: headers,
            body: encodedBody
        )
        return try JSONDecoder().decode(responseType, from: data)
    }

    /// Faz uma chamada sem decodificar JSON, útil para respostas vazias ou binárias.
    public func request(
        path: String,
        method: DatabaseHTTPMethod = .get,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:]
    ) async throws -> Data {
        try await execute(
            path: path,
            method: method,
            queryItems: queryItems,
            headers: headers,
            body: nil
        )
    }

    /// Envia um corpo JSON e devolve os bytes da resposta sem decodificação.
    public func request<Body: Encodable>(
        path: String,
        method: DatabaseHTTPMethod = .post,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Body
    ) async throws -> Data {
        let encodedBody = try JSONEncoder().encode(body)
        return try await execute(
            path: path,
            method: method,
            queryItems: queryItems,
            headers: headers,
            body: encodedBody
        )
    }

    private func execute(
        path: String,
        method: DatabaseHTTPMethod,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data?
    ) async throws -> Data {
        let url = try makeURL(path: path, queryItems: queryItems)
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body

        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw DatabaseServerClientError.invalidHTTPResponse
        }
        guard (200..<300).contains(response.statusCode) else {
            throw DatabaseServerClientError.httpStatusCode(response.statusCode)
        }
        return data
    }

    private func makeURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              components.host != nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw DatabaseServerClientError.invalidBaseURL
        }

        let relativePath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let pathSegments = relativePath.split(separator: "/")
        guard !relativePath.contains("?"),
              !relativePath.contains("#"),
              !pathSegments.contains(".."),
              !pathSegments.contains(".") else {
            throw DatabaseServerClientError.invalidRelativePath
        }

        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = [basePath, relativePath]
            .filter { !$0.isEmpty }
            .joined(separator: "/")
            .withLeadingSlash

        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw DatabaseServerClientError.invalidBaseURL
        }
        return url
    }

    private static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }
}

public enum DatabaseServerClientError: Error, LocalizedError {
    case invalidBaseURL
    case invalidRelativePath
    case invalidHTTPResponse
    case httpStatusCode(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "A URL base precisa ser HTTP ou HTTPS e não pode conter credenciais, query ou fragmento."
        case .invalidRelativePath:
            return "O caminho da rota precisa ser relativo e não pode conter query, fragmento ou segmentos de travessia."
        case .invalidHTTPResponse:
            return "O servidor retornou uma resposta HTTP inválida."
        case .httpStatusCode(let statusCode):
            return "O servidor respondeu com o código HTTP \(statusCode)."
        }
    }
}

private extension String {
    var withLeadingSlash: String {
        hasPrefix("/") ? self : "/" + self
    }
}
