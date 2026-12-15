import Foundation

/// The navigation graph of a Lunii-format story (decoded `ni`, `li`, `ri`, `si`).
public struct StoryGraph: Sendable {
    public struct Transition: Sendable, Equatable {
        /// First entry of the action node in `li`.
        public var actionStart: Int
        public var optionCount: Int
        public var optionIndex: Int
    }

    public struct Node: Sendable {
        public var image: String?
        public var sound: String?
        public var ok: Transition?
        public var home: Transition?
        public var wheel: Bool
        public var okEnabled: Bool
        public var homeEnabled: Bool
        public var pause: Bool
        public var autoplay: Bool
    }

    public var nodes: [Node]
    /// Flattened action node options (stage node indices).
    public var actions: [Int]

    public init(ni: Data, li: Data, ri: Data, si: Data) throws {
        func names(_ d: Data, folder: String) -> [String] {
            let text = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
            var out: [String] = []
            var i = text.startIndex
            while text.distance(from: i, to: text.endIndex) >= 12 {
                let j = text.index(i, offsetBy: 12)
                out.append("\(folder)/" + text[i..<j].replacingOccurrences(of: "\\", with: "/"))
                i = j
            }
            return out
        }
        let images = names(ri, folder: "rf"), sounds = names(si, folder: "sf")
        guard ni.count >= 0x200 else { throw LuniiMetadata.ParseError.truncated }
        let headerSize = Int(ni.uint32LE(at: 4)), nodeSize = Int(ni.uint32LE(at: 8)), count = Int(ni.uint32LE(at: 12))
        guard nodeSize >= 32, ni.count >= headerSize + nodeSize * count else { throw LuniiMetadata.ParseError.truncated }
        actions = stride(from: 0, to: li.count - li.count % 4, by: 4).map { Int(li.int32LE(at: $0)) }
        nodes = (0..<count).map { n in
            let o = headerSize + n * nodeSize
            func t(_ at: Int) -> Transition? {
                let s = Int(ni.int32LE(at: o + at))
                return s < 0 ? nil : Transition(actionStart: s, optionCount: Int(ni.int32LE(at: o + at + 4)), optionIndex: Int(ni.int32LE(at: o + at + 8)))
            }
            let ri = Int(ni.int32LE(at: o)), si = Int(ni.int32LE(at: o + 4))
            let c = { (k: Int) in nodeSize >= 42 && ni.uint16LE(at: o + 32 + 2 * k) == 1 }
            return Node(image: images.indices.contains(ri) ? images[ri] : nil,
                        sound: sounds.indices.contains(si) ? sounds[si] : nil,
                        ok: t(8), home: t(20), wheel: c(0), okEnabled: c(1), homeEnabled: c(2), pause: c(3), autoplay: c(4))
        }
    }

    /// Stage nodes reachable from a transition (the menu the wheel scrolls through).
    public func options(_ t: Transition) -> [Int] {
        guard t.actionStart >= 0, t.actionStart + t.optionCount <= actions.count else { return [] }
        return Array(actions[t.actionStart..<(t.actionStart + t.optionCount)])
    }
}

/// Plays a story the way the device does: the wheel scrolls through a menu, OK and Home follow transitions.
public struct StorySimulator: Sendable {
    public let graph: StoryGraph
    public private(set) var current = 0
    /// Menu the wheel scrolls through, and position in it.
    public private(set) var menu: [Int] = [0]
    public private(set) var position = 0

    public init(graph: StoryGraph) { self.graph = graph }

    public var node: StoryGraph.Node { graph.nodes[current] }
    public var canScroll: Bool { node.wheel && menu.count > 1 }

    public mutating func wheel(_ step: Int) {
        guard canScroll else { return }
        position = (position + step + menu.count) % menu.count
        current = menu[position]
    }

    public mutating func ok() { follow(node.ok) }

    public mutating func home() {
        if let h = node.home { follow(h) } else { restart() }
    }

    public mutating func restart() {
        current = 0; menu = [0]; position = 0
    }

    /// Called when the current sound ends.
    public mutating func soundFinished() -> Bool {
        guard node.autoplay, node.ok != nil else { return false }
        ok()
        return true
    }

    private mutating func follow(_ t: StoryGraph.Transition?) {
        guard let t else { restart(); return }
        let opts = graph.options(t)
        guard !opts.isEmpty else { restart(); return }
        menu = opts
        // optionIndex -1: the device picks an option at random.
        position = t.optionIndex < 0 ? Int.random(in: 0..<opts.count) : min(t.optionIndex, opts.count - 1)
        current = graph.nodes.indices.contains(opts[position]) ? opts[position] : 0
    }
}
