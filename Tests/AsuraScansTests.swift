import Foundation
import Testing
@testable import MihonReader

struct AsuraScansTests {
    private let source = AsuraScansSource()

    @Test func parseListPageExtractsSeriesMetadataAndSkipsLockedLatestChapters() {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let payload: [String: Any] = [
            "data": [
                [
                    "id": 2013,
                    "slug": "surviving-the-game-as-a-barbarian",
                    "title": "Surviving The Game as a Barbarian",
                    "cover": "https://cdn.asurascans.com/covers/barbarian.webp",
                    "status": "ongoing",
                    "type": "manhwa",
                    "last_chapter_at": "2026-12-09T15:21:26.778Z",
                    "genres": [
                        ["id": 1, "name": "Action", "slug": "action"],
                        ["id": 16, "name": "Fantasy", "slug": "fantasy"],
                    ],
                    "latest_chapters": [
                        [
                            "id": 271_999,
                            "number": 173,
                            "slug": "chapter-173",
                            "is_premium": true,
                            "published_at": "2026-12-09T15:21:26.778Z",
                        ],
                        [
                            "id": 271_334,
                            "number": 172,
                            "slug": "chapter-172",
                            "is_premium": false,
                            "published_at": "2026-12-03T04:20:50.530534Z",
                        ],
                    ],
                ]
            ],
            "meta": [
                "total": 428,
                "per_page": 20,
                "has_more": true,
            ],
        ]

        let page = source.parseListPage(payload, page: 1, now: now)
        #expect(page.hasNextPage)
        #expect(page.items.count == 1)

        let item = page.items[0]
        #expect(item.sourceId == "asurascans")
        #expect(item.remoteUrl == "surviving-the-game-as-a-barbarian")
        #expect(item.title == "Surviving The Game as a Barbarian")
        #expect(item.coverUrl == "https://cdn.asurascans.com/covers/barbarian.webp")
        #expect(item.languages == ["en"])
        #expect(item.genres == ["Action", "Fantasy", "Manhwa"])
        #expect(!item.hasFullMetadata)
        #expect(item.latestChapterName == "Cap. 172")
        #expect(item.latestChapterDate == DateParsing.iso("2026-12-03T04:20:50.530534Z"))

        let lastPage = source.parseListPage([
            "data": payload["data"]!,
            "meta": ["total": 20, "per_page": 20, "has_more": false],
        ], page: 1, now: now)
        #expect(!lastPage.hasNextPage)

        let emptyPage = source.parseListPage([
            "data": [],
            "meta": ["total": 0, "per_page": 20, "has_more": true],
        ], page: 2, now: now)
        #expect(!emptyPage.hasNextPage)
    }

    @Test func parseDetailStripsHTMLAndCollectsAliases() throws {
        let payload: [String: Any] = [
            "series": [
                "slug": "reborn-as-a-hatchling",
                "title": "Reborn as a Hatchling",
                "alt_titles": ["Hatchling Rebirth", "이무기 환생"],
                "alternative_titles": ["Hatchling Rebirth", "Dragon Steps"],
                "description": "<p>After 999 years, Imugi wakes up reborn as a hatchling.</p>",
                "author": "Author A",
                "artist": "Studio B",
                "status": "ongoing",
                "type": "manhwa",
                "cover": "https://cdn.asurascans.com/covers/hatchling.webp",
                "genres": [
                    ["name": "Adventure"],
                    ["name": "Comedy"],
                ],
            ]
        ]

        let detail = try source.parseDetail(payload, remoteUrl: "reborn-as-a-hatchling")
        #expect(detail.remoteUrl == "reborn-as-a-hatchling")
        #expect(detail.title == "Reborn as a Hatchling")
        #expect(detail.author == "Author A")
        #expect(detail.artist == "Studio B")
        #expect(detail.description == "After 999 years, Imugi wakes up reborn as a hatchling.")
        #expect(detail.status == 1)
        #expect(detail.genres == ["Adventure", "Comedy", "Manhwa"])
        #expect(detail.altTitles == ["Hatchling Rebirth", "이무기 환생", "Dragon Steps"])
        #expect(detail.coverUrl == "https://cdn.asurascans.com/covers/hatchling.webp")
    }

    @Test func parseChaptersFiltersLockedAndFormatsUnlocked() {
        let now = DateParsing.iso("2026-12-09T15:00:00Z")!
        let payload: [String: Any] = [
            "data": [
                [
                    "id": 1,
                    "number": 175,
                    "slug": "chapter-175",
                    "title": "Premium Lock",
                    "is_premium": true,
                    "published_at": "2026-12-09T14:00:00Z",
                ],
                [
                    "id": 2,
                    "number": 174,
                    "slug": "chapter-174",
                    "title": "Future Early Access",
                    "is_premium": false,
                    "early_access_until": "2026-12-09T18:00:00Z",
                    "published_at": "2026-12-09T13:00:00Z",
                ],
                [
                    "id": 3,
                    "number": 173,
                    "slug": "chapter-173",
                    "title": "Expired Early Access",
                    "is_premium": false,
                    "early_access_until": "2026-12-09T12:00:00Z",
                    "published_at": "2026-12-09T10:00:00Z",
                ],
                [
                    "id": 4,
                    "number": 10.5,
                    "slug": "chapter-10-5",
                    "title": "Bonus",
                    "is_premium": false,
                    "published_at": "2026-11-25T21:31:56.88Z",
                ],
            ]
        ]

        let chapters = source.parseChapters(payload, mangaRemoteUrl: "barbarian", now: now)
        #expect(chapters.map(\.remoteUrl) == ["chapter-173", "chapter-10-5"])
        #expect(chapters[0].name == "Chapter 173: Expired Early Access")
        #expect(chapters[0].chapterNumber == 173)
        #expect(chapters[0].orderIndex == 0)
        #expect(chapters[0].scanlator == "Asura Scans")
        #expect(chapters[0].language == "en")
        #expect(chapters[0].sourceId == "asurascans")
        #expect(chapters[0].mangaRemoteUrl == "barbarian")

        #expect(chapters[1].name == "Chapter 10.5: Bonus")
        #expect(chapters[1].chapterNumber == 10.5)
        #expect(chapters[1].orderIndex == 1)
        #expect(chapters[1].uploadDate == DateParsing.iso("2026-11-25T21:31:56.88Z"))
    }

    @Test func parsePagesExtractsImagesAndRejectsLocked() throws {
        let valid: [String: Any] = [
            "data": [
                "is_locked": false,
                "chapter": [
                    "pages": [
                        ["url": "https://cdn.asurascans.com/1.webp", "width": 800, "height": 1200],
                        ["url": "https://cdn.asurascans.com/2.webp", "width": 800, "height": 1400],
                    ]
                ],
            ]
        ]
        let pages = try source.parsePages(valid)
        #expect(pages.count == 2)
        #expect(pages[0].pageNumber == 1)
        #expect(pages[0].imageUrl == "https://cdn.asurascans.com/1.webp")
        #expect(pages[0].width == 800)
        #expect(pages[0].height == 1200)
        #expect(pages[0].referer == "https://asurascans.com/")
        #expect(pages[1].pageNumber == 2)

        let locked: [String: Any] = [
            "data": [
                "is_locked": true,
                "chapter": ["pages": []],
            ]
        ]
        #expect(throws: HTTPError.self) { try source.parsePages(locked) }

        let empty: [String: Any] = [
            "data": [
                "is_locked": false,
                "chapter": ["pages": []],
            ]
        ]
        #expect(throws: HTTPError.self) { try source.parsePages(empty) }
    }

    @Test func normalizesSlugsAndParsesAllAsuraTimestamps() {
        #expect(AsuraScansSource.normalizeSlug("surviving-the-game-as-a-barbarian") == "surviving-the-game-as-a-barbarian")
        #expect(AsuraScansSource.normalizeSlug("https://asurascans.com/comics/surviving-the-game-as-a-barbarian-c3ec229b") == "surviving-the-game-as-a-barbarian")
        #expect(AsuraScansSource.normalizeSlug("/series/solo-leveling-a1b2c3d4/") == "solo-leveling")

        #expect(AsuraScansSource.normalizeChapterSlug("chapter-172") == "chapter-172")
        #expect(AsuraScansSource.normalizeChapterSlug("/comics/foo/chapters/chapter-172/") == "chapter-172")

        for ts in [
            "2026-12-09T15:21:26.778Z",
            "2026-11-25T21:31:56.88Z",
            "2026-12-06T20:05:43.5405Z",
            "2026-12-08T09:55:45.815581Z",
            "2024-07-13T02:15:04Z",
        ] {
            #expect(DateParsing.iso(ts) != nil, "Timestamp \(ts) deveria ser válido")
        }
    }
}
