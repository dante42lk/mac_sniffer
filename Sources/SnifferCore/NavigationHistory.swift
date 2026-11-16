public struct NavigationHistory<Element> {
    private var stack: [Element] = []
    private var index = -1

    public init() {}

    public private(set) var current: Element?

    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index >= 0 && index < stack.count - 1 }

    public mutating func visit(_ element: Element) {
        stack.removeSubrange((index + 1)...)
        stack.append(element)
        index = stack.count - 1
        current = element
    }

    public mutating func goBack() -> Element? {
        guard canGoBack else { return nil }
        index -= 1
        current = stack[index]
        return current
    }

    public mutating func goForward() -> Element? {
        guard canGoForward else { return nil }
        index += 1
        current = stack[index]
        return current
    }

    public mutating func reset() {
        stack.removeAll()
        index = -1
        current = nil
    }
}
