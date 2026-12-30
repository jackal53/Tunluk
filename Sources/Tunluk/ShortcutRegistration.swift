/// Keep the working direction registered while retrying the other one.
enum ShortcutFailure {
    case handler, forward, backward, both
}

struct ShortcutRegistration<Handle> {
    private var forward: Handle?
    private var backward: Handle?

    mutating func retry(handlerReady: Bool, register: (_ backwards: Bool) -> Handle?) -> ShortcutFailure? {
        guard handlerReady else { return .handler }
        if forward == nil { forward = register(false) }
        if backward == nil { backward = register(true) }
        switch (forward, backward) {
        case (nil, nil): return .both
        case (nil, _): return .forward
        case (_, nil): return .backward
        default: return nil
        }
    }

    mutating func clear(unregister: (Handle) -> Void) {
        if let forward { unregister(forward) }
        if let backward { unregister(backward) }
        forward = nil
        backward = nil
    }
}
