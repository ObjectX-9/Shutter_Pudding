import SwiftUI

struct CommunityUser: Identifiable, Codable, Equatable, Sendable { let id: String; let name: String }
struct CommunityPost: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let title: String
    let body: String
    let author: CommunityUser
    let createdAt: Double
    let recipe: SavedCameraRecipe?
    let imageURL: String?
    let tags: [String]
    let processed: Bool
    let parameters: [String: String]
    let version: Int
    let likes: Int
    let liked: Bool
    let saved: Bool
    let status: String
    let following: Bool
    var parameterSources: [String: String]? = nil
}
struct CommunityComment: Identifiable, Codable { let id: String; let body: String; let author: CommunityUser; let createdAt: Double; let status: String }
struct CommunityRequest: Identifiable, Codable { let id: String; let kind: String; let reason: String; let status: String; let response: String; let targetID: String }
struct ModerationItem: Identifiable, Codable {
    let id: String; let kind: String; let text: String; let targetID: String; let status: String
    var targetKind: String? = nil
    var isPublication: Bool { ["posts", "comments", "courses", "challenges"].contains(kind) }
    var targetTable: String? { ["post": "posts", "comment": "comments", "course": "courses", "challenge": "challenges"][targetKind ?? ""] }
}
struct CommunityModerationDecision: Identifiable, Codable {
    let id: String; let kind: String; let title: String; let status: String; let response: String
    let createdAt: Double; let moderator: String
}
struct CommunityAcknowledgment: Codable { let ok: Bool }
struct CommunitySwitch: Codable { let enabled: Bool; var version: Int? = nil }
struct CommunityComplaint: Codable { let targetID: String; let kind: String; let reason: String }
struct CommunityPostPayload: Codable {
    let title: String
    let body: String
    let recipe: SavedCameraRecipe?
    let imageData: String?
    let tags: [String]
    let processed: Bool
    let parameters: [String: String]
    let version: Int
    var parameterSources: [String: String]? = nil
    var removeImage: Bool? = nil
}

private final class CommunityRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Community API origins are explicit; a redirect must not forward account tokens.
        completionHandler(nil)
    }
}

@MainActor
final class CommunityService: ObservableObject {
    static let shared = CommunityService()
    @Published private(set) var posts: [CommunityPost] = []
    @Published private(set) var user: CommunityUser?
    @Published private(set) var message: String?
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var isOffline = false
    @Published private(set) var serverAddress: String
    private var token: String?
    private var filter = (search: "", tag: "", order: "featured", scope: "all", scene: "", color: "", brand: "", model: "")
    private var generation = UUID()
    private var displayedFilters: [String]?
    private var filterSignature: [String] { [filter.search, filter.tag, filter.order, filter.scope, filter.scene, filter.color, filter.brand, filter.model] }
    private let session: URLSession
    private let delegate = CommunityRedirectDelegate()
    private var tokenKey: String { "community:" + serverAddress }
    private var cacheURL: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("community-cache.json") }
    var isConfigured: Bool { !serverAddress.isEmpty }

    private struct AccountSession: Codable { let user: CommunityUser; let token: String }
    private struct Credentials: Codable { let login: String; let password: String; let name: String }
    private struct ServerCache: Codable { let server: String; let posts: [CommunityPost] }

    init() {
        serverAddress = UserDefaults.standard.string(forKey: "community.serverAddress") ?? ""
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30; config.timeoutIntervalForResource = 1800
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        if let data = AppSecureStorage.read("community:" + serverAddress), let saved = try? JSONDecoder().decode(AccountSession.self, from: data) { user = saved.user; token = saved.token }
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode(ServerCache.self, from: data), cached.server == serverAddress {
            posts = cached.posts; displayedFilters = filterSignature
            isOffline = !posts.isEmpty
        }
    }

    func configure(_ address: String) throws {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw CameraError.message("社区服务需填写独立的 HTTPS 地址，不是相机 CCAPI 地址。")
        }
        guard value != serverAddress else { return }
        generation = UUID(); serverAddress = value; token = nil; user = nil; posts = []; hasMore = false; isLoading = false; displayedFilters = nil
        UserDefaults.standard.set(value, forKey: "community.serverAddress")
        if let data = AppSecureStorage.read(tokenKey), let saved = try? JSONDecoder().decode(AccountSession.self, from: data) { user = saved.user; token = saved.token }
    }

    func signIn(login: String, password: String, name: String, register: Bool) async throws {
        let origin = serverAddress
        let account: AccountSession = try await request(register ? "auth/register" : "auth/login", method: "POST", body: Credentials(login: login, password: password, name: name), authenticated: false)
        guard serverAddress == origin else { throw CameraError.message("服务地址已变化，请在当前服务重新登录。") }
        try AppSecureStorage.write(JSONEncoder().encode(account), key: tokenKey)
        user = account.user; token = account.token
        await refresh()
    }

    func signOut() async throws {
        let _: CommunityAcknowledgment = try await request("auth/logout", method: "POST")
        clearAccount()
    }
    func forgetLocalSession() { clearAccount() }
    private func clearAccount() {
        AppSecureStorage.remove(tokenKey); user = nil; token = nil; posts = []; generation = UUID()
        isLoading = false; hasMore = false; isOffline = false; displayedFilters = nil
        try? FileManager.default.removeItem(at: cacheURL)
    }
    func deleteAccount() async throws {
        let _: CommunityAcknowledgment = try await request("me", method: "DELETE")
        clearAccount()
    }
    func updateName(_ name: String) async throws {
        struct Profile: Codable { let name: String }
        let updated: CommunityUser = try await request("me", method: "PATCH", body: Profile(name: name))
        if let token { try AppSecureStorage.write(JSONEncoder().encode(AccountSession(user: updated, token: token)), key: tokenKey) }
        user = updated
    }

    func refresh(search: String? = nil, tag: String? = nil, order: String? = nil, scope: String? = nil,
                 scene: String? = nil, color: String? = nil, brand: String? = nil, model: String? = nil) async {
        if let search { filter.search = search }; if let tag { filter.tag = tag }; if let order { filter.order = order }; if let scope { filter.scope = scope }
        if let scene { filter.scene = scene }; if let color { filter.color = color }; if let brand { filter.brand = brand }; if let model { filter.model = model }
        let ticket = UUID(); generation = ticket
        if displayedFilters != filterSignature { posts = []; hasMore = false }
        isLoading = true
        defer { if generation == ticket { isLoading = false } }
        do {
            guard isConfigured else { throw CameraError.message("社区服务尚未配置。本地配方、课程与相机功能可独立使用。") }
            let page: [CommunityPost] = try await request("posts", queries: queries(offset: 0))
            guard generation == ticket else { return }
            posts = page; displayedFilters = filterSignature; hasMore = page.count == 30; message = nil; isOffline = false
            if filter.scope == "all" && [filter.search, filter.tag, filter.scene, filter.color, filter.brand, filter.model].allSatisfy(\.isEmpty) {
                try? JSONEncoder().encode(ServerCache(server: serverAddress, posts: page)).write(to: cacheURL, options: .atomic)
            }
        } catch { if generation == ticket { message = error.localizedDescription; isOffline = true } }
    }
    func more() async {
        guard !isLoading, hasMore else { return }
        let ticket = generation; isLoading = true
        defer { if ticket == generation { isLoading = false } }
        do {
            let page: [CommunityPost] = try await request("posts", queries: queries(offset: posts.count))
            guard ticket == generation else { return }
            let ids = Set(posts.map(\.id)); posts += page.filter { !ids.contains($0.id) }; hasMore = page.count == 30
        } catch { if generation == ticket { message = error.localizedDescription } }
    }
    private func queries(offset: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "q", value: filter.search), URLQueryItem(name: "tag", value: filter.tag), URLQueryItem(name: "order", value: filter.order), URLQueryItem(name: "scope", value: filter.scope), URLQueryItem(name: "offset", value: String(offset)),
         URLQueryItem(name: "scene", value: filter.scene), URLQueryItem(name: "color", value: filter.color),
         URLQueryItem(name: "brand", value: filter.brand), URLQueryItem(name: "model", value: filter.model)]
    }

    struct FeedFilters: Decodable {
        var scenes: [String] = []
        var colors: [String] = []
        var brands: [String] = []
        var models: [String] = []
    }
    func feedFilters(scope: String) async throws -> FeedFilters { try await request("posts/filters", queries: [.init(name: "scope", value: scope)]) }

    func loadPost(_ id: String, version: Int? = nil) async throws -> CommunityPost {
        let origin = serverAddress
        do {
            let post: CommunityPost = try await request("posts/" + id, queries: version.map { [URLQueryItem(name: "version", value: String($0))] } ?? [])
            guard origin == serverAddress else { throw CameraError.message("社区服务已变化，请在当前服务重新读取作品。") }
            CameraRecipeLibrary.shared.updateSource(server: origin, postID: id, version: post.version, status: post.status == "approved" ? "available" : "pending")
            return post
        } catch {
            if origin == serverAddress, (error as? CommunityHTTPError)?.status == 404 {
                CameraRecipeLibrary.shared.updateSource(server: origin, postID: id, version: version, status: "unavailable")
            }
            throw error
        }
    }
    func recipeSnapshot(for post: CommunityPost) -> SavedCameraRecipe? {
        guard var recipe = post.recipe else { return nil }
        recipe.sourceReference = RecipeSourceReference(server: serverAddress, postID: post.id, postVersion: post.version, status: "unchecked")
        return recipe
    }
    func refreshRecipeSource(_ reference: RecipeSourceReference) async throws -> RecipeSourceReference {
        guard reference.server == serverAddress, UUID(uuidString: reference.postID) != nil else { throw CameraError.message("请先连接来源社区服务。") }
        var result = reference
        do {
            let post = try await loadPost(reference.postID, version: reference.postVersion)
            result.status = post.status == "approved" ? "available" : "pending"
        } catch {
            guard reference.server == serverAddress, (error as? CommunityHTTPError)?.status == 404 else { throw error }
            result.status = "unavailable"
        }
        result.checkedAt = Date()
        return result
    }
    func publish(_ payload: CommunityPostPayload, postID: String? = nil) async throws -> CommunityPost {
        let result: CommunityPost = try await request(postID.map { "posts/" + $0 } ?? "posts", method: postID == nil ? "POST" : "PUT", body: payload)
        await refresh(); message = "作品已提交审核，可在「我的」查看当前版本与处理状态。"; return result
    }
    func delete(_ post: CommunityPost) async throws {
        let _: CommunityAcknowledgment = try await request("posts/" + post.id, method: "DELETE"); posts.removeAll { $0.id == post.id }
    }
    func action(_ post: CommunityPost, kind: String, enabled: Bool) async throws -> CommunityPost {
        let result: CommunityPost = try await request("posts/\(post.id)/actions/\(kind)", method: "PUT", body: CommunitySwitch(enabled: enabled, version: post.version))
        if let index = posts.firstIndex(where: { $0.id == result.id }) { posts[index] = result }
        return result
    }
    func comments(_ id: String) async throws -> [CommunityComment] { try await request("posts/\(id)/comments") }
    func comment(_ id: String, text: String) async throws {
        struct TextBody: Codable { let body: String }
        let _: CommunityComment = try await request("posts/\(id)/comments", method: "POST", body: TextBody(body: text))
    }
    func deleteComment(_ id: String) async throws { let _: CommunityAcknowledgment = try await request("comments/" + id, method: "DELETE") }
    func relation(_ id: String, kind: String, enabled: Bool) async throws {
        let _: CommunityAcknowledgment = try await request("users/\(id)/\(kind)", method: "PUT", body: CommunitySwitch(enabled: enabled))
        if kind == "block", enabled { posts.removeAll { $0.author.id == id } }
    }
    func complain(_ value: CommunityComplaint, appeal: Bool) async throws {
        let _: CommunityAcknowledgment = try await request(appeal ? "appeals" : "reports", method: "POST", body: value)
    }
    func blocks() async throws -> [CommunityUser] { try await request("me/blocks") }
    func requests() async throws -> [CommunityRequest] { try await request("me/requests") }
    func exportData() async throws -> URL {
        let data = try await requestData("me/export")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("布丁个人数据.json")
        try data.write(to: url, options: .atomic); return url
    }
    func moderation(token: String) async throws -> [ModerationItem] { try await request("moderation", extraHeaders: ["X-Admin-Token": token]) }
    func moderate(_ item: ModerationItem, status: String, response: String, token: String, featured: Bool = false) async throws {
        struct Decision: Codable { let kind: String; let status: String; let response: String; let featured: Bool }
        let _: CommunityAcknowledgment = try await request("moderation/" + item.id, method: "PUT", body: Decision(kind: item.kind, status: status, response: response, featured: featured), extraHeaders: ["X-Admin-Token": token])
    }
    func imageURL(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/images/"), let base = URL(string: serverAddress),
              let url = Optional(base.appendingPathComponent(String(path.dropFirst()))), url.host == base.host, url.scheme == "https" else { return nil }
        return url
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", queries: [URLQueryItem] = [], extraHeaders: [String: String] = [:]) async throws -> T {
        try JSONDecoder().decode(T.self, from: await requestData(path, method: method, queries: queries, extraHeaders: extraHeaders))
    }
    private func request<T: Decodable, Body: Encodable>(_ path: String, method: String, body: Body, authenticated: Bool = true, extraHeaders: [String: String] = [:]) async throws -> T {
        let encoded = try JSONEncoder().encode(body)
        let data = try await requestData(path, method: method, body: encoded, authenticated: authenticated, extraHeaders: extraHeaders)
        return try JSONDecoder().decode(T.self, from: data)
    }
    private func requestData(_ path: String, method: String = "GET", body: Data? = nil, authenticated: Bool = true,
                             queries: [URLQueryItem] = [], extraHeaders: [String: String] = [:]) async throws -> Data {
        guard isConfigured, let base = URL(string: serverAddress), base.scheme == "https",
              var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { throw CameraError.message("请先配置社区 HTTPS 服务地址。") }
        components.queryItems = queries.isEmpty ? nil : queries
        guard let url = components.url else { throw CameraError.message("社区地址无效。") }
        var request = URLRequest(url: url)
        request.httpMethod = method; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if authenticated, let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(JSONValue.self, from: data))?["detail"]?.text
            let messages = (try? JSONDecoder().decode(JSONValue.self, from: data))?["detail"]?.array?.compactMap { $0["msg"]?.text }.joined(separator: "\n")
            throw CommunityHTTPError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, message: detail ?? messages ?? "社区请求失败，请检查互联网连接、账号或服务配置。")
        }
        guard data.count < 30_000_000 else { throw CameraError.message("社区响应过大。") }
        return data
    }
}

struct CommunityPublishDraft: Identifiable, Codable, Equatable {
    let id: UUID
    var title = ""
    var body = ""
    var recipeID = ""
    var tags = "日常"
    var processed = false
    var imageURL: URL?
    var publicCamera = ""
    var publicLens = ""
    var recipeSnapshot: SavedCameraRecipe?
    var publicParameters: [String: String]?
    var parameterSources: [String: String]?
    var removeImage: Bool?
    var originalPost: CommunityPost?
    var parameters: [String: String] {
        var values = publicParameters ?? [:]
        values["机型"] = publicCamera; values["镜头"] = publicLens
        return values.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

@MainActor
final class CommunityDraftLibrary: ObservableObject {
    static let shared = CommunityDraftLibrary()
    @Published private(set) var drafts: [CommunityPublishDraft]
    init() { drafts = UserDefaults.standard.data(forKey: "community.publishDrafts").flatMap { try? JSONDecoder().decode([CommunityPublishDraft].self, from: $0) } ?? [] }
    func save(_ draft: CommunityPublishDraft) {
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[index] = draft } else { drafts.insert(draft, at: 0) }
        persist()
    }
    func remove(_ id: UUID) { drafts.removeAll { $0.id == id }; persist() }
    private func persist() { if let data = try? JSONEncoder().encode(drafts) { UserDefaults.standard.set(data, forKey: "community.publishDrafts") } }
}

extension CommunityService {
    func getUserSync() async throws -> UserSyncEnvelope { try await request("me/sync") }
    func putUserSync(_ value: UserSyncEnvelope) async throws -> UserSyncEnvelope { try await request("me/sync", method: "PUT", body: value) }
    var privateMediaScope: String? { user.map { FileIntegrity.namespace(server: serverAddress, userID: $0.id) } }
    func privateBackups(offset: Int = 0, limit: Int = 1000) async throws -> [PrivateMediaBackup] { try await request("me/media", queries: [.init(name: "offset", value: String(offset)), .init(name: "limit", value: String(limit))]) }
    func privateBackup(_ id: String) async throws -> PrivateMediaBackup {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("私有文件标识无效。") }
        return try await request("me/media/" + id + "/info")
    }
    func mediaMetadata(_ id: String, revision: Int? = nil) async throws -> PrivateMediaMetadataEnvelope {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("私有文件标识无效。") }
        return try await request("me/media/" + id + "/metadata", queries: revision.map { [.init(name: "revision", value: String($0))] } ?? [])
    }
    func mediaMetadataVersions(_ id: String, offset: Int = 0) async throws -> [PrivateMediaMetadataEnvelope] {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("私有文件标识无效。") }
        return try await request("me/media/" + id + "/metadata/versions", queries: [.init(name: "offset", value: String(offset))])
    }
    func putMediaMetadata(_ id: String, value: PrivateMediaMetadataUpdate) async throws -> PrivateMediaMetadataEnvelope {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("私有文件标识无效。") }
        return try await request("me/media/" + id + "/metadata", method: "PUT", body: value)
    }
    func deletePrivateBackup(_ id: String) async throws {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("私有文件标识无效。") }
        let _: CommunityAcknowledgment = try await request("me/media/" + id, method: "DELETE")
    }

    func uploadPrivateMedia(_ file: URL) async throws -> PrivateMediaBackup {
        guard let token, let base = URL(string: serverAddress), base.scheme == "https" else { throw CameraError.message("请登录已配置的私有服务。") }
        let scope = privateMediaScope
        let bytes = (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes > 0, bytes <= 1_000_000_000 else { throw CameraError.message("私有备份支持大于零且不超过 1 GB 的文件。") }
        let checksum = try await Task.detached { try FileIntegrity.digest(file) }.value
        try Task.checkCancellation()
        guard privateMediaScope == scope else { throw CameraError.message("私有服务或账号已变化，本次备份停止。") }
        var request = URLRequest(url: base.appendingPathComponent("me/media"))
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), forHTTPHeaderField: "X-File-Name")
        request.setValue(checksum, forHTTPHeaderField: "X-File-Checksum")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let detail = (try? JSONDecoder().decode(JSONValue.self, from: data))?["detail"]?.text
            throw CameraError.message(detail ?? "文件备份失败，原文件仍在本机。")
        }
        try Task.checkCancellation()
        guard privateMediaScope == scope else { throw CameraError.message("私有服务或账号已变化，请在原账号查看备份结果。") }
        let result = try JSONDecoder().decode(PrivateMediaBackup.self, from: data)
        guard UUID(uuidString: result.id) != nil, result.checksum == checksum, result.bytes == bytes else { throw CameraError.message("云端文件完整性未能确认，请刷新备份状态。") }
        return result
    }

    func downloadPrivateMedia(_ backup: PrivateMediaBackup) async throws -> URL {
        guard let token, let base = URL(string: serverAddress), base.scheme == "https" else { throw CameraError.message("请登录已配置的私有服务。") }
        try Task.checkCancellation()
        guard let scope = privateMediaScope, UUID(uuidString: backup.id) != nil, FileIntegrity.validDigest(backup.checksum) else { throw CameraError.message("私有文件身份或校验信息无效。") }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("RestoredBackups/" + scope + "/" + backup.id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let free = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard backup.bytes > 0, backup.bytes <= 1_000_000_000, free > backup.bytes + 50_000_000 else { throw CameraError.message("文件大小无效或手机剩余空间不足。") }
        var name = String(backup.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_").components(separatedBy: .controlCharacters).joined().prefix(255))
        if name.isEmpty || name == "." || name == ".." { name = backup.id }
        let target = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: target.path) {
            let digest = try await Task.detached { try FileIntegrity.digest(target) }.value
            try Task.checkCancellation()
            guard privateMediaScope == scope else { throw CameraError.message("私有服务或账号已变化，停止恢复。") }
            if digest == backup.checksum { return target }
        }
        var request = URLRequest(url: base.appendingPathComponent("me/media/" + backup.id))
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CameraError.message("私有备份读取失败，请检查账号与文件状态。") }
        let bytes = (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let digest = try await Task.detached { try FileIntegrity.digest(temporary) }.value
        try Task.checkCancellation()
        guard privateMediaScope == scope else { throw CameraError.message("私有服务或账号已变化，停止恢复。") }
        guard bytes == backup.bytes, digest == backup.checksum else { throw CameraError.message("下载完整性校验失败，未加入本地素材。") }
        if FileManager.default.fileExists(atPath: target.path) { throw CameraError.message("目标路径已有不同文件，未覆盖。") }
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }
}

struct CommunityHTTPError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

extension CommunityService {
    func creatorCourses(search: String = "", mine: Bool = false, offset: Int = 0) async throws -> [CreatorCourse] {
        try await request("learning/courses", queries: [.init(name: "q", value: search), .init(name: "scope", value: mine ? "mine" : "all"), .init(name: "offset", value: String(offset))])
    }
    func creatorCourse(_ id: String, version: Int? = nil) async throws -> CreatorCourse {
        try await request("learning/courses/" + id, queries: version.map { [.init(name: "version", value: String($0))] } ?? [])
    }
    func publishCourse(_ value: CreatorCoursePayload, id: String?) async throws -> CreatorCourse {
        var publicValue = value; publicValue.recipe = value.recipe?.publicSnapshot
        return try await request(id.map { "learning/courses/" + $0 } ?? "learning/courses", method: id == nil ? "POST" : "PUT", body: publicValue)
    }
    func removeCourse(_ id: String) async throws {
        let _: CommunityAcknowledgment = try await request("learning/courses/" + id, method: "DELETE")
        CreatorLearningLibrary.shared.removeUnavailable(id, server: serverAddress)
    }
    func retryCourseVideo(_ id: String) async throws { let _: CommunityAcknowledgment = try await request("learning/courses/" + id + "/retry-video", method: "POST") }
    func photographyChallenges(search: String = "", mine: Bool = false, offset: Int = 0) async throws -> [PhotographyChallenge] {
        try await request("challenges", queries: [.init(name: "q", value: search), .init(name: "scope", value: mine ? "mine" : "all"), .init(name: "offset", value: String(offset))])
    }
    func photographyChallenge(_ id: String) async throws -> PhotographyChallenge { try await request("challenges/" + id) }
    func publishChallenge(_ value: ChallengePayload, id: String?) async throws -> PhotographyChallenge {
        var publicValue = value; publicValue.recipe = value.recipe?.publicSnapshot
        return try await request(id.map { "challenges/" + $0 } ?? "challenges", method: id == nil ? "POST" : "PUT", body: publicValue)
    }
    func removeChallenge(_ id: String) async throws { let _: CommunityAcknowledgment = try await request("challenges/" + id, method: "DELETE") }
    func challengeEntries(_ id: String, offset: Int = 0) async throws -> [ChallengeEntry] { try await request("challenges/" + id + "/entries", queries: [.init(name: "offset", value: String(offset))]) }
    func submitChallenge(_ id: String, post: CommunityPost) async throws {
        struct Entry: Codable { let postID: String; let postVersion: Int }
        let _: CommunityAcknowledgment = try await request("challenges/" + id + "/entries", method: "POST", body: Entry(postID: post.id, postVersion: post.version))
    }
    func withdrawChallenge(_ id: String, entry: ChallengeEntry) async throws {
        let _: CommunityAcknowledgment = try await request("challenges/\(id)/entries/\(entry.post.id)/\(entry.post.version)", method: "DELETE")
    }
    func myCommunityPosts(offset: Int = 0) async throws -> [CommunityPost] { try await request("posts", queries: [.init(name: "scope", value: "mine"), .init(name: "offset", value: String(offset))]) }
    func findCreators(_ query: String) async throws -> [CommunityUser] { try await request("creators", queries: [.init(name: "q", value: query)]) }
    func inviteCreator(_ target: String, challengeID: String) async throws {
        struct Target: Codable { let targetID: String }
        let _: CommunityAcknowledgment = try await request("challenges/" + challengeID + "/collaborators", method: "POST", body: Target(targetID: target))
    }
    func creatorCollaborations() async throws -> [CreatorCollaboration] { try await request("me/collaborations") }
    func respondToCollaboration(_ id: String, accepted: Bool) async throws {
        struct Response: Codable { let accepted: Bool }
        let _: CommunityAcknowledgment = try await request("me/collaborations/" + id, method: "PUT", body: Response(accepted: accepted))
    }
    func creatorVideoURL(_ video: CreatorCourseVideo) -> URL? {
        guard video.status == "ready", UUID(uuidString: video.id) != nil, let base = URL(string: serverAddress), base.scheme == "https" else { return nil }
        return base.appendingPathComponent("learning/videos/" + video.id)
    }
    private func localCreatorVideoTarget(_ video: CreatorCourseVideo) throws -> URL {
        guard UUID(uuidString: video.id) != nil else { throw CameraError.message("课程视频标识无效。") }
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CreatorVideos/" + CameraPairingRequest.fingerprint(Data(serverAddress.utf8)).replacingOccurrences(of: ":", with: ""), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(video.id + ".mp4")
    }
    func cachedCreatorVideo(_ video: CreatorCourseVideo) async throws -> URL? {
        let target = try localCreatorVideoTarget(video)
        guard FileManager.default.fileExists(atPath: target.path), let size = video.bytes, let checksum = video.checksum,
              (try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == size else { return nil }
        return try await Task.detached { try FileIntegrity.digest(target) }.value == checksum ? target : nil
    }
    func downloadCreatorVideo(_ video: CreatorCourseVideo) async throws -> URL {
        if let cached = try await cachedCreatorVideo(video) { return cached }
        guard let url = creatorVideoURL(video), let size = video.bytes, let checksum = video.checksum, size > 0, size <= 300_000_000 else { throw CameraError.message("课程视频尚未完成处理。") }
        let target = try localCreatorVideoTarget(video)
        let free = try target.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free > size + 50_000_000 else { throw CameraError.message("空间不足，未开始缓存视频。") }
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CommunityHTTPError(status: (response as? HTTPURLResponse)?.statusCode ?? 0, message: "课程视频不可用或已下架。") }
        let actual = try await Task.detached { try FileIntegrity.digest(temporary) }.value
        guard actual == checksum, (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == size else { throw CameraError.message("课程视频完整性未通过核对，未标记缓存完成。") }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }
}

extension CommunityService {
    func moderationCourse(_ id: String, token: String) async throws -> CreatorCourse { try await request("moderation/courses/" + id, extraHeaders: ["X-Admin-Token": token]) }
    func moderationChallenge(_ id: String, token: String) async throws -> PhotographyChallenge { try await request("moderation/challenges/" + id, extraHeaders: ["X-Admin-Token": token]) }
    func myModerationDecisions() async throws -> [CommunityModerationDecision] { try await request("me/moderation") }
    func moderationVideo(_ video: CreatorCourseVideo, token: String) async throws -> URL {
        guard UUID(uuidString: video.id) != nil, let base = URL(string: serverAddress), base.scheme == "https",
              let size = video.bytes, size > 0, size <= 300_000_000, let checksum = video.checksum else { throw CameraError.message("视频尚未准备完成。") }
        var request = URLRequest(url: base.appendingPathComponent("moderation/videos/" + video.id))
        request.setValue(token, forHTTPHeaderField: "X-Admin-Token")
        let (temporary, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw CameraError.message("审核视频不可用，请检查审核权限或处理状态。") }
        let digest = try await Task.detached { try FileIntegrity.digest(temporary) }.value
        guard (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == size, digest == checksum else { throw CameraError.message("审核视频完整性未通过核对。") }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }
}
