import CereaCore
import SwiftUI

/// Asks before a slash command runs for the first time, or after it changed: the shell lines it runs
/// and the files it reads, as the computer lists them. Return does not run it: it may still be on its way from the field.
struct CommandConfirmSheet: View {
    let command: AgentCommandConfirm
    let run: () -> Void
    let cancel: () -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: PlainText.visible(L("Run /\(command.name)?"))).textFont(16, .semibold)
                    .accessibilityAddTraits(.isHeader)
                Text(command.fromProject ? L("This command comes from the folder's repository.")
                        : L("This command is set up on the computer."))
                    .textFont(12).foregroundStyle(Color.inkMuted)
            }
            Text(L("Look at what it does before you run it. You are asked again when it changes."))
                .textFont(12).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !command.arguments.isEmpty {
                        MonoBox(title: L("Arguments"), text: PlainText.visible(command.arguments), lines: nil)
                    }
                    ForEach(Array(command.shell.enumerated()), id: \.offset) { _, line in
                        MonoBox(title: L("Shell command"), text: PlainText.visible(line), lines: nil)
                    }
                    if command.mayBeShortened {
                        Text(L("The computer may have shortened what is shown here."))
                            .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    if command.runsShell && command.shell.isEmpty {
                        Text(L("It runs shell commands that the computer did not list."))
                            .textFont(12).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    if !command.files.isEmpty {
                        MonoBox(title: L("Files it reads"), text: PlainText.visible(command.files.joined(separator: "\n")),
                                lines: nil)
                    }
                }
            }
            .frame(height: 260)
            HStack(spacing: 8) {
                Spacer()
                Button(L("Cancel")) { cancel() }.buttonStyle(AppButtonStyle()).keyboardShortcut(.cancelAction)
                Button(L("Run")) { run() }.buttonStyle(AppButtonStyle(kind: .primary))
            }
        }
        .padding(20)
        .frame(width: (520 * min(scale, 1.3)).rounded())
    }
}
