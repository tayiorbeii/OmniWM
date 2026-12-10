// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

struct NodeId: Hashable, Equatable {
    let uuid: UUID

    init() {
        uuid = UUID()
    }
}

class NiriNode {
    let id: NodeId
    weak var parent: NiriNode?
    private(set) var children: [NiriNode] = [] {
        didSet { invalidateChildrenCache() }
    }

    var size: CGFloat = 1.0
    weak var pinReleasedFrom: NiriRoot?

    var frame: CGRect?
    var renderedFrame: CGRect?

    init() {
        id = NodeId()
    }

    func invalidateChildrenCache() {
        parent?.invalidateChildrenCache()
    }

    func invalidateAxisSolveInputs() {
        parent?.invalidateAxisSolveInputs()
    }

    func findRoot() -> NiriRoot? {
        var current: NiriNode? = self
        while let node = current {
            if let root = node as? NiriRoot {
                return root
            }
            current = node.parent
        }
        return nil
    }

    func firstChild() -> NiriNode? {
        children.first
    }

    func nextSibling() -> NiriNode? {
        guard let parent else { return nil }
        guard let index = parent.children.firstIndex(where: { $0 === self }) else { return nil }
        let nextIndex = index + 1
        guard nextIndex < parent.children.count else { return nil }
        return parent.children[nextIndex]
    }

    func prevSibling() -> NiriNode? {
        guard let parent else { return nil }
        guard let index = parent.children.firstIndex(where: { $0 === self }) else { return nil }
        guard index > 0 else { return nil }
        return parent.children[index - 1]
    }

    func appendChild(_ child: NiriNode) {
        child.detach()
        child.parent = self
        children.append(child)
        didAdopt(child)
    }

    func insertionIndex(_ index: Int, for _: NiriNode) -> Int {
        index
    }

    private func didAdopt(_ child: NiriNode) {
        let root = findRoot()
        root?.registerNode(child)
        if let releasedFrom = child.pinReleasedFrom {
            child.pinReleasedFrom = nil
            if releasedFrom !== root { releasedFrom.releasePin(of: child) }
        }
    }

    func insertBefore(_ child: NiriNode, reference: NiriNode) {
        guard let index = children.firstIndex(where: { $0 === reference }) else {
            return
        }
        child.detach()
        child.parent = self
        children.insert(child, at: insertionIndex(index, for: child))
        didAdopt(child)
    }

    func insertAfter(_ child: NiriNode, reference: NiriNode) {
        guard let index = children.firstIndex(where: { $0 === reference }) else {
            return
        }
        child.detach()
        child.parent = self
        children.insert(child, at: insertionIndex(index + 1, for: child))
        didAdopt(child)
    }

    func detach() {
        guard let parent else { return }
        let root = findRoot()
        if let pinRoot = parent as? NiriRoot, pinRoot.pinnedCanvas?.primaryColumnId == id { pinReleasedFrom = pinRoot }
        parent.children.removeAll { $0 === self }
        self.parent = nil
        root?.unregisterNode(self)
    }

    func remove() {
        detach()
        if let releasedFrom = pinReleasedFrom {
            pinReleasedFrom = nil
            releasedFrom.releasePin(of: self)
        }
        children.removeAll()
    }

    func swapWith(_ sibling: NiriNode) {
        guard let parent,
              parent === sibling.parent,
              let myIndex = parent.children.firstIndex(where: { $0 === self }),
              let sibIndex = parent.children.firstIndex(where: { $0 === sibling })
        else {
            return
        }
        parent.children.swapAt(myIndex, sibIndex)
    }

    func insertChild(_ child: NiriNode, at index: Int) {
        child.detach()
        child.parent = self
        let clampedIndex = max(0, min(insertionIndex(index, for: child), children.count))
        children.insert(child, at: clampedIndex)
        didAdopt(child)
    }
}
