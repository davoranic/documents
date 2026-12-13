//  Motion.swift
//  How the windows move.
//
//  Opening a document moves two things: the shelf, which changes to its close
//  form and steps aside into the corner, and the document, which fades in
//  where the shelf was. They happen one after the other, and each of them is
//  one movement rather than many.

import AppKit
import SwiftUI
import QuartzCore

enum Motion {
    /// A document window arriving, and leaving.
    static let appearing: TimeInterval = 0.22
    static let leaving: TimeInterval = 0.14

    /// The shelf changing between its full and its close form: the site under
    /// each name giving up its room, the lines going, the rows drawing in.
    /// All of it together, as one change.
    static let reshaping: TimeInterval = 0.22

    /// The shelf's window travelling between where it was and the corner.
    static let travelling: TimeInterval = 0.26

    /// How much of a movement is still to run when the next one starts, so
    /// that one leads into the next instead of the two looking like separate
    /// events.
    static let lead: TimeInterval = 0.05

    /// The shape every movement here takes: eased at both ends, so it leaves
    /// slowly, gathers pace, and settles slowly.
    static let ease: (x1: Double, y1: Double, x2: Double, y2: Double) = (0.4, 0.0, 0.2, 1.0)

    static var timing: CAMediaTimingFunction {
        CAMediaTimingFunction(
            controlPoints: Float(ease.x1), Float(ease.y1), Float(ease.x2), Float(ease.y2))
    }

    /// Whether the Mac is set to reduce motion. The windows still have to end
    /// up where they belong, so every movement is still made — in no time at
    /// all, as a change rather than as a journey.
    static var reduced: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func curve(_ seconds: TimeInterval) -> Animation {
        .timingCurve(ease.x1, ease.y1, ease.x2, ease.y2, duration: reduced ? 0 : seconds)
    }

    /// Runs changes to windows on that curve, and says when they have settled.
    @MainActor
    static func run(
        _ seconds: TimeInterval,
        _ changes: () -> Void,
        then settled: (() -> Void)? = nil
    ) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? 0 : seconds
            context.timingFunction = timing
            context.allowsImplicitAnimation = true
            changes()
        } completionHandler: {
            settled?()
        }
    }

    /// The same, for code that is written in the order things happen.
    @MainActor
    static func settle(_ seconds: TimeInterval, _ changes: @escaping () -> Void) async {
        await withCheckedContinuation { carry in
            run(seconds, changes, then: { carry.resume() })
        }
    }

    static func pause(_ seconds: TimeInterval) async {
        // With motion reduced there is nothing running to wait for.
        if reduced { return }
        try? await Task.sleep(for: .seconds(seconds))
    }
}
