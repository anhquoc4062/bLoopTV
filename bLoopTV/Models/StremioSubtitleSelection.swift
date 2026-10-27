import Foundation

enum StremioSubtitleSelection {
    static func merge(source: [StremioStreamSubtitle], other: [StremioStreamSubtitle]) -> [StremioStreamSubtitle] {
        let source = source.map { subtitle in
            var subtitle = subtitle
            subtitle.isSourceSubtitle = true
            return subtitle
        }
        // Source entries win when the same URL also appears in supplemental subtitles.
        return unique(source + other)
    }

    static func orderedTracks(_ tracks: [PlexMediaPartStream]) -> [PlexMediaPartStream] {
        let subtitles = tracks.filter { $0.streamType == 3 }
        let source = subtitles.filter(\.isSourceSubtitle)
        let other = subtitles.filter { !$0.isSourceSubtitle }
        let vi = other.filter { languageTag($0.languageTag) == "vi" }
        let en = other.filter { languageTag($0.languageTag) == "en" }
        let remaining = other.filter { languageTag($0.languageTag).isEmpty }
        return source + vi + en + remaining
    }

    /// Match language codes/names as words, not substrings of arbitrary filenames.
    static func languageTag(_ value: String?) -> String {
        let value = (value ?? "").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = Set(value.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
        if !words.isDisjoint(with: ["vi", "vie", "vietnamese", "viet", "viesub", "vietsub"]) { return "vi" }
        if !words.isDisjoint(with: ["en", "eng", "english", "engsub"]) { return "en" }
        return ""
    }

    static func languageTag(for subtitle: StremioStreamSubtitle) -> String {
        let tag = languageTag(subtitle.lang)
        return tag.isEmpty ? languageTag(subtitle.name) : tag
    }

    static func unique(_ subtitles: [StremioStreamSubtitle]) -> [StremioStreamSubtitle] {
        var urls = Set<String>()
        return subtitles.filter { !$0.url.isEmpty && urls.insert($0.url).inserted }
    }

    /// Only the supplemental `subtitles` list is limited; stream-provided tracks stay intact.
    static func supplemental(_ subtitles: [StremioStreamSubtitle]) -> [StremioStreamSubtitle] {
        let subtitles = unique(subtitles)
        return subtitles.filter { languageTag(for: $0) == "vi" }
            + Array(subtitles.filter { languageTag(for: $0) == "en" }.prefix(2))
    }
}
