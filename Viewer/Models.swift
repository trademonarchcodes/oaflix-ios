import Foundation

struct Title: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    var synopsis: String?
    var poster_url: String?
    var poster_path: String?
    var backdrop_url: String?
    var backdrop_path: String?
    var video_url: String?
    var video_path: String?
    var trailer_path: String?
    var release_date: String?
    var genres: [String]?
    var content_type: String?
    var is_featured: Bool?
    var is_published: Bool?
    var moderation_status: String?
    var parent_content_id: String?
    var season_number: Int?
    var episode_number: Int?
    var episode_title: String?
    var intro_id: String?
    var intro_start_seconds: Double?
    var intro_end_seconds: Double?
    var audio_tracks: [AudioTrack]?
    var part_number: Int?
    var content_warnings: [String]?
    var subtitle_tracks: [SubtitleTrack]?
    var playback_sources: [Rendition]?
    var content_rating: String?
    var runtime_minutes: Int?
    var kind: String { content_type ?? "movie" }
    var approved: Bool { is_published == true && moderation_status == "approved" }
    var released: Bool {
        guard let value = release_date, !value.isEmpty else { return true }
        return releaseDate.map { $0 <= Date() } ?? false
    }
    var releaseDate: Date? {
        guard let value = release_date, !value.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: value) { return date }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: value)
    }
    var displayName: String { episode_title ?? title }
    var featurePath: String? {
        if let preferred = playback_sources?.first(where: { $0.isDefault == true && !$0.path.isEmpty }) { return preferred.path }
        if let path = video_path, !path.isEmpty { return path }
        if let path = playback_sources?.first(where: { !$0.path.isEmpty })?.path { return path }
        if let url = video_url, !url.isEmpty { return url }
        return nil
    }
    func source(quality: PlayerQuality, audio: AudioTrack? = nil) -> String? {
        // Studio publishes alternate-language video renditions under audio_tracks.
        if let audio, !audio.path.isEmpty { return audio.path }
        guard let height = quality.maxHeight else { return featurePath }
        let options = (playback_sources ?? []).filter { !$0.path.isEmpty && ($0.height ?? 0) > 0 }
            .sorted { ($0.height ?? 0) < ($1.height ?? 0) }
        return options.last(where: { ($0.height ?? 0) <= height })?.path ?? options.first?.path ?? featurePath
    }
    var playbackLabel: String {
        switch kind {
        case "episode": return "S\(season_number ?? 1) · E\(episode_number ?? 1)"
        case "movie_part": return "Part \(part_number ?? 1)"
        default: return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
struct SubtitleTrack: Codable, Hashable { let path: String; var label: String?; var language: String? }
enum PlaybackSubtitlePolicy {
    static func automatic(_ tracks: [SubtitleTrack], languages: [String]) -> SubtitleTrack? {
        func code(_ raw: String) -> String {
            raw.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init) ?? ""
        }
        for preferred in languages {
            if let matching = tracks.first(where: { !$0.path.isEmpty && $0.language.map(code) == code(preferred) }) { return matching }
        }
        return tracks.first(where: { !$0.path.isEmpty })
    }
}
struct AudioTrack: Codable, Hashable {
    let path: String
    var label: String?
    var language: String?
    var displayLabel: String { label ?? language ?? "Audio" }
}
enum PlayerQuality: String, CaseIterable, Identifiable {
    case auto = "Auto", dataSaver = "Data Saver", standard = "Standard", high = "High"
    var id: String { rawValue }
    var maxHeight: Int? {
        switch self {
        case .auto: return nil
        case .dataSaver: return 360
        case .standard: return 480
        case .high: return 1080
        }
    }
    var peakBitRate: Double {
        switch self {
        case .auto: return 0
        case .dataSaver: return 1_000_000
        case .standard: return 2_500_000
        case .high: return 8_000_000
        }
    }
}
struct Rendition: Codable, Hashable {
    let path: String
    var height: Int?
    var label: String?
    var isDefault: Bool?
    enum CodingKeys: String, CodingKey { case path, height, label; case isDefault = "default" }
}
struct Intro: Codable {
    let id: String
    let intro_kind: String
    let storage_path: String
    let is_default: Bool?
}
struct Catalog {
    var titles: [Title] = []
    var artwork: [String: URL] = [:]
    var intros: [Intro] = []
    func available(_ title: Title) -> Bool {
        guard title.approved && title.released else { return false }
        if title.kind == "episode" {
            guard let parent = titles.first(where: { $0.id == title.parent_content_id }),
                  parent.kind == "series", parent.approved, parent.released else { return false }
        }
        return true
    }
    func children(_ title: Title) -> [Title] {
        titles.filter { $0.parent_content_id == title.id && available($0) }.sorted {
            ($0.season_number ?? 0, $0.episode_number ?? 0, $0.part_number ?? 0) < ($1.season_number ?? 0, $1.episode_number ?? 0, $1.part_number ?? 0)
        }
    }
    func nextEpisode(after title: Title) -> Title? {
        if title.kind == "movie_part", let parentID = title.parent_content_id {
            let parts = titles.filter { $0.kind == "movie_part" && $0.parent_content_id == parentID && available($0) }
                .sorted { ($0.part_number ?? 0) < ($1.part_number ?? 0) }
            guard let index = parts.firstIndex(where: { $0.id == title.id }), index + 1 < parts.count else { return nil }
            return parts[index + 1]
        }
        guard title.kind == "episode", let parentID = title.parent_content_id,
              let parent = titles.first(where: { $0.id == parentID && $0.kind == "series" }) else { return nil }
        let episodes = children(parent)
        guard let index = episodes.firstIndex(where: { $0.id == title.id }), index + 1 < episodes.count else { return nil }
        return episodes[index + 1]
    }
    func image(_ title: Title, wide: Bool = false) -> URL? {
        let path = wide ? title.backdrop_path : title.poster_path
        let raw = wide ? title.backdrop_url : title.poster_url
        return path.flatMap { artwork[$0] } ?? raw.flatMap { URL(string: $0) }
            ?? (wide ? image(title) : nil)
    }
}
struct Segment: Equatable {
    enum Kind: String, Codable { case brand, creator, feature }
    let kind: Kind
    let duration: Double
}
struct Cursor: Codable, Equatable {
    let kind: Segment.Kind
    let seconds: Double
}
enum PlaybackTimeline {
    static let nextCountdownSeconds = 5
    static func skipTarget(kind: Segment.Kind, duration: Double, position: Double, introStart: Double?, introEnd: Double?) -> Cursor? {
        if kind == .creator { return Cursor(kind: .feature, seconds: 0) }
        guard kind == .feature, duration.isFinite, position.isFinite,
              let end = introEnd, end.isFinite, end > 0, end < duration else { return nil }
        let start = max(0, introStart ?? 0)
        guard start.isFinite, start < end, position >= start, position < end else { return nil }
        return Cursor(kind: .feature, seconds: end)
    }
    static func nextHint(kind: Segment.Kind, duration: Double, position: Double) -> Int? {
        guard kind == .feature, duration.isFinite, duration > 0, position.isFinite, position >= 0 else { return nil }
        let remaining = duration - position
        guard remaining > 0, remaining <= Double(nextCountdownSeconds) else { return nil }
        return Int(ceil(remaining))
    }
    static func total(_ segments: [Segment]) -> Double? {
        guard !segments.isEmpty, segments.allSatisfy({ $0.duration.isFinite && $0.duration > 0 }) else { return nil }
        return segments.reduce(0) { $0 + $1.duration }
    }
    static func position(_ segments: [Segment], _ cursor: Cursor) -> Double? {
        guard total(segments) != nil, let index = segments.firstIndex(where: { $0.kind == cursor.kind }), cursor.seconds.isFinite else { return nil }
        return segments.prefix(index).reduce(0) { $0 + $1.duration } + min(max(0, cursor.seconds), segments[index].duration)
    }
    static func target(_ segments: [Segment], _ global: Double) -> Cursor? {
        guard let length = total(segments), global.isFinite else { return nil }
        var remaining = min(max(0, global), length)
        for (index, segment) in segments.enumerated() {
            if remaining < segment.duration || index == segments.count - 1 { return Cursor(kind: segment.kind, seconds: min(remaining, segment.duration)) }
            remaining -= segment.duration
        }
        return nil
    }
}
