//
//  AniListQueries.swift
//  BocchiPlayer
//
//  The GraphQL documents BocchiPlayer sends, adapted from Shiru's (common/modules/providers/anilist).
//  Lists and searches ask for the `card` fields; an anime's page asks for `full`.
//

import Foundation

nonisolated enum AniListQueries {
    static let card = """
    id
    idMal
    title { romaji english native userPreferred }
    description(asHtml: false)
    startDate { year month day }
    endDate { year month day }
    season
    seasonYear
    format
    status
    episodes
    duration
    averageScore
    genres
    isFavourite
    coverImage { extraLarge large medium color }
    isAdult
    bannerImage
    synonyms
    popularity
    countryOfOrigin
    nextAiringEpisode { episode airingAt timeUntilAiring }
    mediaListEntry { id status progress repeat score updatedAt startedAt { year month day } completedAt { year month day } }
    """

    static let summary = """
    id idMal type format status episodes seasonYear isAdult averageScore
    title { romaji english native userPreferred }
    coverImage { extraLarge large medium color }
    startDate { year month day }
    endDate { year month day }
    """

    static let full = card + """
    source
    trending
    tags { name rank isGeneralSpoiler isMediaSpoiler }
    trailer { id site }
    streamingEpisodes { title thumbnail }
    externalLinks { site url }
    airingSchedule(page: 1, perPage: 500) { nodes { episode airingAt } }
    relations { edges { relationType(version: 2) node { \(summary) } } }
    studios(sort: NAME, isMain: true) { nodes { name } }
    recommendations(page: 1, perPage: 16, sort: RATING_DESC) { nodes { mediaRecommendation { \(summary) } } }
    """

    static let viewer = """
    query { Viewer { id name avatar { large medium } options { titleLanguage displayAdultContent } mediaListOptions { scoreFormat } } }
    """

    static let media = """
    query($id: Int) { Media(id: $id, type: ANIME) { \(full) } }
    """

    static let page = """
    query($page: Int, $perPage: Int, $sort: [MediaSort], $search: String, $onList: Boolean, $status: [MediaStatus],
          $season: MediaSeason, $seasonYear: Int, $genre: [String], $genreNot: [String], $tag: [String], $tagNot: [String],
          $format: [MediaFormat], $ids: [Int], $isAdult: Boolean) {
      Page(page: $page, perPage: $perPage) {
        pageInfo { hasNextPage total }
        media(type: ANIME, id_in: $ids, search: $search, sort: $sort, onList: $onList, status_in: $status, season: $season,
              seasonYear: $seasonYear, genre_in: $genre, genre_not_in: $genreNot, tag_in: $tag, tag_not_in: $tagNot,
              format_in: $format, format_not: MUSIC, isAdult: $isAdult) {
          \(card)
          externalLinks { site url }
        }
      }
    }
    """

    static let userLists = """
    query($userId: Int) {
      MediaListCollection(userId: $userId, type: ANIME, sort: UPDATED_TIME_DESC, forceSingleCompletedList: true) {
        lists { status entries { media { \(card) } } }
      }
    }
    """

    /// The last episode of each anime that came out, as `a<id>`.
    static func lastAired(_ ids: [Int]) -> String {
        "{ " + ids.map { "a\($0): Page(perPage: 1) { airingSchedules(mediaId: \($0), notYetAired: false, sort: TIME_DESC) { episode airingAt } }" }
            .joined(separator: " ") + " }"
    }

    static let schedule = """
    query($page: Int, $from: Int, $to: Int) {
      Page(page: $page, perPage: 50) {
        pageInfo { hasNextPage }
        airingSchedules(airingAt_greater: $from, airingAt_lesser: $to, sort: TIME) {
          id episode airingAt media { \(card) }
        }
      }
    }
    """

    static let notifications = """
    query($page: Int) {
      Page(page: $page, perPage: 50) {
        notifications(resetNotificationCount: false, type_in: [AIRING, RELATED_MEDIA_ADDITION]) {
          ... on AiringNotification { id type episode createdAt media { \(summary) } }
          ... on RelatedMediaAdditionNotification { id type createdAt media { \(summary) } }
        }
      }
    }
    """

    static let saveEntry = """
    mutation($mediaId: Int, $status: MediaListStatus, $progress: Int, $repeat: Int, $score: Float,
             $startedAt: FuzzyDateInput, $completedAt: FuzzyDateInput) {
      SaveMediaListEntry(mediaId: $mediaId, status: $status, progress: $progress, repeat: $repeat, score: $score,
                         startedAt: $startedAt, completedAt: $completedAt) {
        id status progress repeat score updatedAt
        startedAt { year month day } completedAt { year month day }
      }
    }
    """

    static let deleteEntry = """
    mutation($id: Int) { DeleteMediaListEntry(id: $id) { deleted } }
    """

    static let toggleFavourite = """
    mutation($id: Int) { ToggleFavourite(animeId: $id) { anime { nodes { id } } } }
    """

    /// Up to 10 candidates for each of several titles in one request (`v0`, `v1`…), as Shiru's
    /// compound search does when naming torrent files.
    static func compoundSearch(count: Int) -> String {
        let vars = (0..<count).map { "$v\($0): String" }.joined(separator: ", ")
        let pages = (0..<count).map {
            "v\($0): Page(perPage: 10) { media(type: ANIME, search: $v\($0), status_not: CANCELLED) { id title { romaji english native userPreferred } synonyms } }"
        }.joined(separator: "\n")
        return "query(\(vars)) {\n\(pages)\n}"
    }
}
