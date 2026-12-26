import SnapIDCore
import Testing

@Test func mapsStarCountsToRatings() {
    let ratings: [Rating] = [.none, .one, .two, .three, .four, .five]
    for (stars, rating) in ratings.enumerated() {
        #expect(Rating(rawValue: stars) == rating)
        #expect(rating.rawValue == stars)
    }
}

@Test(arguments: [-1, 6, Int.min, Int.max])
func rejectsInvalidStarCounts(_ stars: Int) {
    #expect(Rating(rawValue: stars) == nil)
}
