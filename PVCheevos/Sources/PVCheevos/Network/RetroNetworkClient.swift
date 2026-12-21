import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Network client for RetroAchievements API communication
@available(iOS 15.0, tvOS 15.0, macOS 12.0, *)
public actor RetroNetworkClient: Sendable {
    private let urlSession: URLSessionProtocol
    private let baseURL: URL

    /// Initialize the network client
    /// - Parameter urlSession: URLSession to use for requests (defaults to shared session)
    public init(urlSession: URLSessionProtocol = URLSession.shared) {
        self.urlSession = urlSession
        self.baseURL = URL(string: "https://retroachievements.org/API")!
    }

    /// Perform a GET request to the RetroAchievements API
    /// - Parameters:
    ///   - endpoint: The API endpoint path
    ///   - parameters: Query parameters to include in the request
    /// - Returns: The response data
    /// - Throws: RetroError for various error conditions
    public func performRequest(
        endpoint: String,
        parameters: [String: String] = [:]
    ) async throws -> Data {
        var urlComponents = URLComponents(url: baseURL.appendingPathComponent(endpoint), resolvingAgainstBaseURL: false)!

        // Add parameters as query items
        if !parameters.isEmpty {
            urlComponents.queryItems = parameters.map { URLQueryItem(name: $0.key, value: $0.value) }
        }

        guard let url = urlComponents.url else {
            throw RetroError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("RetroAchievements-Swift-Client", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RetroError.invalidResponse
            }

            switch httpResponse.statusCode {
            case 200...299:
                return data
            case 401:
                throw RetroError.unauthorized
            case 404:
                throw RetroError.notFound
            case 429:
                throw RetroError.rateLimitExceeded
            case 400...499:
                // Try to parse error response
                if let errorResponse = try? JSONDecoder().decode(ErrorResponse.self, from: data) {
                    throw RetroError.serverError(errorResponse.message)
                } else {
                    throw RetroError.serverError("Client error")
                }
            case 500...599:
                throw RetroError.serverError("Server error")
            default:
                throw RetroError.serverError("Unknown error")
            }
        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.network(error)
        }
    }

    /// Perform a request and decode the JSON response
    /// - Parameters:
    ///   - endpoint: The API endpoint path
    ///   - parameters: Query parameters to include in the request
    ///   - responseType: The type to decode the response to
    /// - Returns: The decoded response object
    /// - Throws: RetroError for various error conditions
    public func performRequest<T: Codable>(
        endpoint: String,
        parameters: [String: String] = [:],
        responseType: T.Type
    ) async throws -> T {
        let data = try await performRequest(endpoint: endpoint, parameters: parameters)

        do {
            let decoder = JSONDecoder()
            return try decoder.decode(responseType, from: data)
        } catch {
            throw RetroError.invalidResponse
        }
    }

    /// Perform login with username and password
    /// - Parameters:
    ///   - username: RetroAchievements username
    ///   - password: RetroAchievements password
    /// - Returns: Login response with token if successful
    /// - Throws: RetroError if the request fails
    public func login(username: String, password: String) async throws -> LoginResponse {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw RetroError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("RetroAchievements-Swift-Client", forHTTPHeaderField: "User-Agent")

        // Parameters for login request
        let parameters = [
            "r": "login",
            "u": username,
            "p": password
        ]

        let body = parameters.map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RetroError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                throw RetroError.serverError("\(httpResponse.statusCode)")
            }

            // Parse the response as JSON
            do {
                let loginResponse = try JSONDecoder().decode(LoginResponse.self, from: data)
                return loginResponse
            } catch {
                // If JSON parsing fails, return a generic error response
                let responseString = String(data: data, encoding: .utf8) ?? "Unknown error"
                return LoginResponse(success: false, user: nil, avatarUrl: nil, token: nil, score: nil, softcoreScore: nil, messages: nil, permissions: nil, accountType: nil, error: responseString)
            }

        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.networkError(error)
        }
    }

    /// Start a game session (RetroArch-style real-time gaming)
    /// - Parameters:
    ///   - username: RetroAchievements username
    ///   - token: Session token from login
    ///   - gameId: Game ID to start session for
    ///   - gameHash: Optional game hash
    /// - Returns: Session start response with unlock data
    /// - Throws: RetroError if the request fails
    public func startSession(username: String, token: String, gameId: Int, gameHash: String? = nil) async throws -> StartSessionResponse {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw RetroError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("PVCheevos-Swift-Client", forHTTPHeaderField: "User-Agent")

        var parameters = [
            "r": "startsession",
            "u": username,
            "t": token,
            "g": "\(gameId)"
        ]

        if let hash = gameHash {
            parameters["h"] = hash
        }

        let body = parameters.map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RetroError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                throw RetroError.serverError("\(httpResponse.statusCode)")
            }

            let sessionResponse = try JSONDecoder().decode(StartSessionResponse.self, from: data)
            return sessionResponse

        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.networkError(error)
        }
    }

    /// Look up a RetroAchievements game ID for a ROM hash.
    /// - Parameters:
    ///   - hash: MD5 hex string of the ROM.
    /// - Returns: The RA game ID, or `nil` if the hash is not in the database.
    /// - Throws: RetroError if the request fails.
    public func getGameId(forHash hash: String) async throws -> Int? {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw RetroError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("PVCheevos-Swift-Client", forHTTPHeaderField: "User-Agent")

        let body = "r=gameid&m=\(hash)"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                throw RetroError.invalidResponse
            }

            struct GameIDResponse: Decodable {
                let success: Bool
                let gameID: Int?
                enum CodingKeys: String, CodingKey {
                    case success = "Success"
                    case gameID = "GameID"
                }
            }

            let decoded = try JSONDecoder().decode(GameIDResponse.self, from: data)
            guard decoded.success, let id = decoded.gameID, id != 0 else { return nil }
            return id
        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.network(error)
        }
    }

    /// Award an achievement unlock to the RetroAchievements server.
    /// - Parameters:
    ///   - achievementId: The numeric achievement ID.
    ///   - hardcore: `true` if earned in hardcore (no save-state) mode.
    ///   - username: RetroAchievements username.
    ///   - token: Session token from login.
    /// - Throws: RetroError if the request fails.
    public func awardAchievement(achievementId: UInt32, hardcore: Bool, username: String, token: String) async throws {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw RetroError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("PVCheevos-Swift-Client", forHTTPHeaderField: "User-Agent")

        let hardcoreFlag = hardcore ? "1" : "0"
        let parameters: [String: String] = [
            "r": "awardachievement",
            "u": username,
            "t": token,
            "a": "\(achievementId)",
            "h": hardcoreFlag
        ]
        let body = parameters.map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw RetroError.invalidResponse
            }
            guard httpResponse.statusCode == 200 else {
                throw RetroError.serverError("HTTP \(httpResponse.statusCode)")
            }

            struct AwardResponse: Decodable {
                let success: Bool
                let error: String?
                enum CodingKeys: String, CodingKey {
                    case success = "Success"
                    case error = "Error"
                }
            }

            // Decode with explicit error so malformed JSON surfaces rather than silently succeeding.
            let decoded = try JSONDecoder().decode(AwardResponse.self, from: data)
            if !decoded.success {
                let msg = decoded.error ?? "Unknown error"
                throw RetroError.serverError(msg)
            }
        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.network(error)
        }
    }

    /// Send a ping update (Rich Presence and session maintenance)
    /// - Parameters:
    ///   - username: RetroAchievements username
    ///   - token: Session token from login
    ///   - gameId: Current game ID (optional)
    ///   - richPresence: Rich presence message (optional)
    /// - Returns: Ping response
    /// - Throws: RetroError if the request fails
    public func ping(username: String, token: String, gameId: Int? = nil, richPresence: String? = nil) async throws -> PingResponse {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else {
            throw RetroError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("PVCheevos-Swift-Client", forHTTPHeaderField: "User-Agent")

        var parameters = [
            "r": "ping",
            "u": username,
            "t": token
        ]

        if let gameId = gameId {
            parameters["g"] = "\(gameId)"
        }

        if let presence = richPresence {
            parameters["m"] = presence
        }

        let body = parameters.map { "\($0.key)=\($0.value)" }
            .joined(separator: "&")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        request.httpBody = body.data(using: .utf8)

        do {
            let (data, response) = try await urlSession.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw RetroError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                throw RetroError.serverError("\(httpResponse.statusCode)")
            }

            let pingResponse = try JSONDecoder().decode(PingResponse.self, from: data)
            return pingResponse

        } catch let retroError as RetroError {
            throw retroError
        } catch {
            throw RetroError.networkError(error)
        }
    }

}

extension RetroNetworkClient {
    private struct Patch: Decodable {
        struct Game: Decodable {
            struct Row: Decodable {
                let ID: Int
                let Title: String
                let Description: String
                let Points: Int
                let Flags: Int
                let BadgeName: String?
            }
            let ID: Int
            let Title: String
            let Achievements: [Row]
        }
        let Success: Bool
        let PatchData: Game
    }

    private struct Unlocks: Decodable {
        let ids: [Int]

        init(from decoder: Decoder) throws {
            struct Envelope: Decodable {
                let Success: Bool
                let UserUnlocks: [Int]
            }
            let container = try decoder.singleValueContainer()
            if let list = try? container.decode([Int].self) {
                ids = list
            } else {
                let response = try container.decode(Envelope.self)
                guard response.Success else { throw RetroError.invalidResponse }
                ids = response.UserUnlocks
            }
        }
    }

    /// Use the same read-only emulator endpoints as rcheevos. Web API keys
    /// and session-start requests are unnecessary for browsing.
    func catalog(gameID: Int, username: String, token: String) async throws -> AchievementCatalog {
        guard gameID > 0, UInt32(exactly: gameID) != nil else { throw RetroError.invalidResponse }
        guard !username.isEmpty, !token.isEmpty else { throw RetroError.authenticationFailed }
        let auth = ["u": username, "t": token, "g": String(gameID)]
        let patch: Patch = try await browse(auth.merging(["r": "patch"]) { _, new in new })
        let game = patch.PatchData
        guard patch.Success, game.ID == gameID else { throw RetroError.invalidResponse }
        var ids = Set<Int>()
        let entries = game.Achievements.compactMap { row -> AchievementCatalog.Entry? in
            guard row.Flags == 3, ids.insert(row.ID).inserted else { return nil }
            return .init(row.ID, row.Title, row.Description, row.Points, badge: row.BadgeName)
        }
        try Task.checkCancellation()
        let unlocks: Unlocks? = try? await browse(auth.merging(["r": "unlocks", "h": "0"]) { _, new in new })
        try Task.checkCancellation()
        return AchievementCatalog(gameID: game.ID, title: game.Title, entries: entries,
                                  earned: unlocks.map { ids.intersection($0.ids) })
    }

    private func browse<T: Decodable>(_ fields: [String: String]) async throws -> T {
        guard let url = URL(string: "https://retroachievements.org/dorequest.php") else { throw RetroError.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Provenance/PVCheevos", forHTTPHeaderField: "User-Agent")
        let body = try fields.map { key, value in
            guard let encoded = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                throw RetroError.invalidResponse
            }
            return key + "=" + encoded
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RetroError.invalidResponse }
        switch http.statusCode {
        case 401, 403: throw RetroError.authenticationFailed
        case 429: throw RetroError.rateLimitExceeded
        case 200: break
        default: throw RetroError.invalidResponse
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
