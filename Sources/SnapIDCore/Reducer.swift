public enum Action: Equatable, Sendable {
    case previous, next
    case select(Int)
    case setRating(Rating)
    case setFlag(Flag)
    case toggleAutoAdvance
}

public enum Effect: Equatable, Sendable {
    case prefetch(around: Int)
    case persist(PhotoID, Cull)
}

public func reduce(_ session: Session, _ action: Action) -> (Session, [Effect]) {
    var result = session
    var effects: [Effect] = []

    func select(_ index: Int) {
        guard session.photos.indices.contains(index), index != session.cursor else { return }
        result.cursor = index
        effects.append(.prefetch(around: index))
    }

    func update(_ edit: (inout Cull) -> Void) {
        guard let cursor = session.cursor else { return }
        let id = session.photos[cursor].id
        let original = session.culls[id] ?? Cull()
        var cull = original
        edit(&cull)
        if cull != original {
            result.culls[id] = cull
            effects.append(.persist(id, cull))
        }
        if session.autoAdvance { select(cursor + 1) }
    }

    switch action {
    case .previous:
        if let cursor = session.cursor { select(cursor - 1) }
    case .next:
        if let cursor = session.cursor { select(cursor + 1) }
    case .select(let index): select(index)
    case .setRating(let rating): update { $0.rating = rating }
    case .setFlag(let flag): update { $0.flag = flag }
    case .toggleAutoAdvance: result.autoAdvance.toggle()
    }
    return (result, effects)
}
