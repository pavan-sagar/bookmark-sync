import Foundation

final class StateStore {
    func load() -> State {
        guard let data = try? Data(contentsOf: Paths.state) else { return State() }
        return (try? JSONDecoder().decode(State.self, from: data)) ?? State()
    }

    func save(_ state: State) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? AtomicFile.write(data, to: Paths.state, mode: 0o600)
    }
}
