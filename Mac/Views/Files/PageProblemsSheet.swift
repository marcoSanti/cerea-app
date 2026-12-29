import CereaCore
import SwiftUI

/// The errors of a page as the message that would ask for a fix, shown before it goes.
struct PageProblemsSheet: View {
    let problems: PageProblems
    /// A reply is being written.
    let waiting: Bool
    let can: Bool
    /// True: send it.
    let done: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Send the problems and ask for a fix")).textFont(13, .semibold)
            Text(L("The page wrote these errors itself. This message will be sent to the assistant:"))
                .textFont(11).foregroundStyle(Color.inkMuted).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: problems.fixRequest).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .frame(height: 220)
            .background(Color.sunken, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            if waiting {
                Text(L("Wait for the current response to finish")).textFont(11).foregroundStyle(Color.inkMuted)
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { done(false) }.keyboardShortcut(.cancelAction)
                Button(L("Send")) { done(true) }.keyboardShortcut(.defaultAction).disabled(!can)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}
