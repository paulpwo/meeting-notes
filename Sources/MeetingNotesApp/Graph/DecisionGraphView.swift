import MeetingNotesCore
import SwiftUI

/// The decisions map of a meeting. STUB: replaced by writer WC.
struct DecisionGraphView: View {
    let insights: MeetingInsights
    /// Speaker display names in order, for coloring people nodes like the transcript.
    let people: [String]
    /// Called with a meeting time (seconds) when the owner clicks a node that has one.
    let onSeek: (Double) -> Void

    var body: some View { Text(verbatim: "Decisions map") }
}
