import Foundation
import SnapIDCore
import Testing

struct ReducerTests {
    let folder = URL(fileURLWithPath: "/synthetic", isDirectory: true)
    var photos: [Photo] {
        ["A", "B"].map { name in
            Photo(id: PhotoID(rawURL: folder.appending(path: "\(name).NEF")),
                  sidecarURL: folder.appending(path: "\(name).xmp"), captureDate: nil, orientation: .up)
        }
    }

    @Test func emptySessionHasNoSelection() {
        let empty = Session(folder: folder, photos: [], autoAdvance: true)
        #expect(empty.cursor == nil)
        #expect(empty.currentPhoto == nil)
        for action in [Action.previous, .next, .select(0), .setRating(.five), .setFlag(.pick)] {
            let (session, effects) = reduce(empty, action)
            #expect(session == empty)
            #expect(effects.isEmpty)
        }
    }

    @Test func movesWithinBoundsAndPrefetchesOnlyOnChange() {
        let first = Session(folder: folder, photos: photos)
        #expect(first.currentPhoto == photos[0])
        let (last, forward) = reduce(first, .next)
        #expect(last.currentPhoto == photos[1])
        #expect(forward == [.prefetch(around: 1)])
        let (back, reverse) = reduce(last, .previous)
        #expect(back == first)
        #expect(reverse == [.prefetch(around: 0)])
        #expect(reduce(first, .select(1)).0 == last)
        for (start, action) in [(first, Action.previous), (last, .next), (first, .select(0)),
                                (first, .select(Int.min)), (last, .select(Int.max))] {
            let (result, effects) = reduce(start, action)
            #expect(result == start)
            #expect(effects.isEmpty)
        }
    }

    @Test func persistsTheEditedPhotoBeforeAdvancing() {
        let a = photos[0].id
        let b = photos[1].id
        let original = Session(folder: folder, photos: photos,
                               culls: [a: Cull(flag: .pick), b: Cull(rating: .two)])
        let (enabled, toggle) = reduce(original, .toggleAutoAdvance)
        #expect(toggle.isEmpty)
        #expect(enabled.autoAdvance)
        let (next, effects) = reduce(enabled, .setRating(.five))
        let rated = Cull(rating: .five, flag: .pick)
        #expect(next.culls == [a: rated, b: Cull(rating: .two)])
        #expect(next.cursor == 1)
        #expect(effects == [.persist(a, rated), .prefetch(around: 1)])
        let (last, flagEffects) = reduce(next, .setFlag(.reject))
        #expect(last.cursor == 1)
        #expect(flagEffects == [.persist(b, Cull(rating: .two, flag: .reject))])
    }

    @Test func unchangedRatingsSkipWritesButStillAdvance() {
        let first = Session(folder: folder, photos: photos,
                            culls: [photos[0].id: Cull(rating: .three)], autoAdvance: true)
        let (next, effects) = reduce(first, .setRating(.three))
        #expect(next.culls == first.culls)
        #expect(next.cursor == 1)
        #expect(effects == [.prefetch(around: 1)])
        #expect(reduce(next, .setRating(.none)).1.isEmpty)
    }

    @Test func clearsRatingAndReplacesFlagWithoutMoving() {
        let id = photos[0].id
        let start = Session(folder: folder, photos: photos, culls: [id: Cull(rating: .one, flag: .pick)])
        let (cleared, effects) = reduce(start, .setRating(.none))
        #expect(effects == [.persist(id, Cull(flag: .pick))])
        let (rejected, flags) = reduce(cleared, .setFlag(.reject))
        #expect(rejected.cursor == 0)
        #expect(rejected.culls[id] == Cull(flag: .reject))
        #expect(flags == [.persist(id, Cull(flag: .reject))])
        #expect(reduce(rejected, .setFlag(.reject)).1.isEmpty)
        let (advanced, edits) = reduce(reduce(rejected, .toggleAutoAdvance).0, .setFlag(.none))
        #expect(advanced.cursor == 1)
        #expect(edits == [.persist(id, Cull()), .prefetch(around: 1)])
    }
}
