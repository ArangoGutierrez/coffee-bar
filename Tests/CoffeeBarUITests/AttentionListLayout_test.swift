// Copyright 2026 Carlos Eduardo Arango Gutierrez
// SPDX-License-Identifier: Apache-2.0

import Testing
import Foundation
@testable import CoffeeBarUI

/// The height bound on the waiting list, asserted as a value.
///
/// M1 design §5.4 forbids asserting on rendered AppKit text, and the same limit
/// covers rendered geometry: nothing in this package can watch the list grow off
/// the bottom of the screen. So the decision is a value on `AttentionListView`,
/// the view applies that value and nothing else, and these checks read the
/// value. `PanelLegalLine_test` makes the same argument for the legal line.
///
/// `theWaitingListDrawsInsideABoundedScrollContainer` in
/// `AppLayerBoundary_test.swift` is the other half of the pair: it fails if the
/// view stops applying the bound. A value with no reader is not a fix.

@Test func aWaitingRowIsTwoCaptionLinesTall() {
    // The measurement everything below rests on.
    //
    // A row draws two Text views: the name (`.caption`) and the state
    // (`.caption2`), with one intra-row gap between them.
    //
    // On macOS both styles resolve to the 10pt system font, whose default line
    // height measures 13.0pt:
    //
    //     NSLayoutManager().defaultLineHeight(
    //         for: NSFont.preferredFont(forTextStyle: .caption1))
    //
    // printed 13.0 for `.caption1` and for `.caption2` on macOS 26.5 at the
    // default text size. So a row is 2 * 13 + 2 = 28pt.
    //
    // Named bug: somebody rewrites the arithmetic around a guessed row height —
    // 20pt "because captions are small" — and the bound then clips the last row
    // in half. A half-row is worse than no row: it reads as a rendering fault.
    #expect(AttentionListView.maximumRowHeight == 28, """
        a waiting row is 2 caption lines of 13pt plus 1 gap of 2pt, \
        which is 28pt. \(AttentionListView.maximumRowHeight) says the row \
        arithmetic no longer describes what a row draws.
        """)
}

@Test func theWaitingListShowsFiveFullRowsAndThenScrolls() {
    // The defect this exists for: with roughly twelve sessions waiting, the list
    // grew without bound and pushed the battery reading, the version line and
    // the legal link off the bottom of the screen.
    //
    // Five rows and the four 8pt gaps between them are 5 * 28 + 4 * 8 = 172pt. A
    // sixth row would need 6 * 28 + 5 * 8 = 208pt. The list was 184pt tall while
    // a row could carry a two-line message, so it takes no more than it did.
    //
    // Below 172 the fifth row is clipped. At 208 a sixth fits, and so does
    // `.infinity`, which compiles, keeps the scroll container in place and
    // restores the defect whole.
    #expect(AttentionListView.visibleRowCount == 5)
    #expect(AttentionListView.maximumListHeight >= 172, """
        the bound is \(AttentionListView.maximumListHeight)pt, under the 172pt \
        that five rows need, so the fifth row draws clipped.
        """)
    #expect(AttentionListView.maximumListHeight < 208, """
        the bound is \(AttentionListView.maximumListHeight)pt, which is room for \
        a sixth row (208pt) or more. The panel is 260pt wide and already dense; \
        the list may not take the footer back.
        """)
}

@Test func theWaitingListBoundLeavesTheRowsThemselvesAlone() {
    // The bound is a height, and nothing else. The row spacings it is derived
    // from are the spacings the view already used before this change — 8pt
    // between rows, 2pt inside one — and they are read from these constants so
    // the derivation above cannot quietly stop describing the layout.
    //
    // Named bug: somebody tunes the bound by opening the row spacing up instead,
    // which changes what every row looks like and leaves the arithmetic in
    // `aWaitingRowIsTwoCaptionLinesTall` describing a row that no longer
    // exists.
    #expect(AttentionListView.rowSpacing == 8,
            "the gap between waiting rows changed; the bound no longer shows 5 rows")
    #expect(AttentionListView.lineSpacing == 2,
            "the gap inside a waiting row changed; the row height arithmetic is stale")
}
