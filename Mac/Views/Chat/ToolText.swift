import CereaCore
import Foundation

/// The web interface's words for what its tools did.
enum ToolText {
    static func verb(_ state: RunState) -> String {
        switch state {
        case .running: L("Using")
        case .waiting: L("Waiting to use")
        case .done: L("Used")
        case .failed: L("Failed to use")
        }
    }

    static func count(_ progress: LiveProgress) -> String {
        let done = progress.done.formatted(.number.precision(.fractionLength(0...1)))
        guard let total = progress.total else { return done }
        return done + "/" + total.formatted(.number.precision(.fractionLength(0...1)))
    }

    /// The call in words, or its name.
    static func label(_ tool: ToolCallState) -> String {
        guard let step = tool.step else { return verb(tool.state) + " " + tool.name }
        let object = step.object
        let words: [String]
        switch step.words {
        case .searchFiles:
            words = object.isEmpty ? [L("Searching files"), L("Searched files"), L("Could not search files")]
                : [L("Searching for “\(object)”"), L("Searched for “\(object)”"), L("Could not search for “\(object)”")]
        case .readFile:
            words = object.isEmpty ? [L("Reading a file"), L("Read a file"), L("Could not read a file")]
                : [L("Reading \(object)"), L("Read \(object)"), L("Could not read \(object)")]
        case .changeFile:
            words = object.isEmpty ? [L("Changing a file"), L("Changed a file"), L("Could not change a file")]
                : [L("Changing \(object)"), L("Changed \(object)"), L("Could not change \(object)")]
        case .writeFile:
            words = object.isEmpty ? [L("Writing a file"), L("Wrote a file"), L("Could not write a file")]
                : [L("Writing \(object)"), L("Wrote \(object)"), L("Could not write \(object)")]
        case .runCode: words = [L("Running code"), L("Ran code"), L("Code failed")]
        case .webSearch:
            words = object.isEmpty ? [L("Searching the web"), L("Searched the web"), L("Could not search the web")]
                : [L("Searching the web for “\(object)”"), L("Searched the web for “\(object)”"), L("Could not search the web for “\(object)”")]
        case .webRead:
            words = object.isEmpty ? [L("Reading a web page"), L("Read a web page"), L("Could not read a web page")]
                : [L("Reading \(object)"), L("Read \(object)"), L("Could not read \(object)")]
        case .searchChats:
            words = object.isEmpty ? [L("Searching past chats"), L("Searched past chats"), L("Could not search past chats")]
                : [L("Searching past chats for “\(object)”"), L("Searched past chats for “\(object)”"), L("Could not search past chats for “\(object)”")]
        case .searchKnowledge:
            words = object.isEmpty ? [L("Searching knowledge"), L("Searched knowledge"), L("Could not search knowledge")]
                : [L("Searching knowledge for “\(object)”"), L("Searched knowledge for “\(object)”"), L("Could not search knowledge for “\(object)”")]
        case .look:
            words = object.isEmpty ? [L("Looking at a file"), L("Looked at a file"), L("Could not look at a file")]
                : [L("Looking at \(object)"), L("Looked at \(object)"), L("Could not look at \(object)")]
        case .createDocument:
            words = object.isEmpty ? [L("Creating a document"), L("Created a document"), L("Could not create a document")]
                : [L("Creating \(object)"), L("Created \(object)"), L("Could not create \(object)")]
        case .convertDocument:
            words = object.isEmpty ? [L("Converting a document"), L("Converted a document"), L("Could not convert a document")]
                : [L("Converting \(object)"), L("Converted \(object)"), L("Could not convert \(object)")]
        case .extractText:
            words = object.isEmpty ? [L("Extracting text"), L("Extracted text"), L("Could not extract text")]
                : [L("Extracting text from \(object)"), L("Extracted text from \(object)"), L("Could not extract text from \(object)")]
        case .transcribe:
            words = object.isEmpty ? [L("Transcribing audio"), L("Transcribed audio"), L("Could not transcribe audio")]
                : [L("Transcribing \(object)"), L("Transcribed \(object)"), L("Could not transcribe \(object)")]
        case .createImage: words = [L("Creating an image"), L("Created an image"), L("Could not create an image")]
        case .createArtifact: words = [L("Creating a document"), L("Created a document"), L("Could not create a document")]
        case .changeArtifact: words = [L("Changing a document"), L("Changed a document"), L("Could not change a document")]
        case .readArtifact: words = [L("Reading a document"), L("Read a document"), L("Could not read a document")]
        case .updatePlan: words = [L("Updating the plan"), L("Updated the plan"), L("Could not update the plan")]
        case .askUser: words = [L("Asking you a question"), L("Asked you a question"), L("Could not ask you a question")]
        case .delegate:
            words = object.isEmpty ? [L("Asking a helper"), L("Asked a helper"), L("Could not ask a helper")]
                : [L("Asking a helper: “\(object)”"), L("Asked a helper: “\(object)”"), L("Could not ask a helper: “\(object)”")]
        case .research: words = [L("Researching"), L("Did research"), L("Research failed")]
        case .loadSkill:
            words = object.isEmpty ? [L("Loading a skill"), L("Loaded a skill"), L("Could not load a skill")]
                : [L("Loading the skill “\(object)”"), L("Loaded the skill “\(object)”"), L("Could not load the skill “\(object)”")]
        case .remember: words = [L("Saving to memory"), L("Saved to memory"), L("Could not save to memory")]
        case .forget: words = [L("Removing from memory"), L("Removed from memory"), L("Could not remove from memory")]
        case .saveNote: words = [L("Saving a project note"), L("Saved a project note"), L("Could not save a project note")]
        case .removeNote: words = [L("Removing a project note"), L("Removed a project note"), L("Could not remove a project note")]
        case .addKnowledge: words = [L("Adding a knowledge file"), L("Added a knowledge file"), L("Could not add a knowledge file")]
        case .updateKnowledge: words = [L("Updating a knowledge file"), L("Updated a knowledge file"), L("Could not update a knowledge file")]
        case .listKnowledge: words = [L("Listing knowledge files"), L("Listed knowledge files"), L("Could not list knowledge files")]
        case .schedule:
            words = object.isEmpty ? [L("Setting up a schedule"), L("Set up a schedule"), L("Could not set up a schedule")]
                : [L("Setting up the schedule “\(object)”"), L("Set up the schedule “\(object)”"), L("Could not set up the schedule “\(object)”")]
        case .agentList: words = [L("Looking up agent sessions"), L("Looked up agent sessions"), L("Could not look up agent sessions")]
        case .agentStart:
            words = object.isEmpty ? [L("Starting an agent session"), L("Started an agent session"), L("Could not start an agent session")]
                : [L("Starting the agent session “\(object)”"), L("Started the agent session “\(object)”"), L("Could not start the agent session “\(object)”")]
        case .agentSend: words = [L("Sending to an agent session"), L("Sent to an agent session"), L("Could not send to an agent session")]
        case .agentRead: words = [L("Reading an agent session"), L("Read an agent session"), L("Could not read an agent session")]
        case .agentStop: words = [L("Stopping an agent session"), L("Stopped an agent session"), L("Could not stop an agent session")]
        case .agentDelete: words = [L("Deleting an agent session"), L("Deleted an agent session"), L("Could not delete an agent session")]
        case .taskStart:
            words = object.isEmpty ? [L("Starting a background task"), L("Started a background task"), L("Could not start a background task")]
                : [L("Starting the background task “\(object)”"), L("Started the background task “\(object)”"), L("Could not start the background task “\(object)”")]
        case .taskRead: words = [L("Checking a background task"), L("Checked a background task"), L("Could not check a background task")]
        case .taskList: words = [L("Listing background tasks"), L("Listed background tasks"), L("Could not list background tasks")]
        case .taskCancel: words = [L("Cancelling a background task"), L("Cancelled a background task"), L("Could not cancel a background task")]
        case .taskSend: words = [L("Sending to a background task"), L("Sent to a background task"), L("Could not send to a background task")]
        case .helpersList: words = [L("Checking this chat's helpers"), L("Checked this chat's helpers"), L("Could not check this chat's helpers")]
        case .helpersArchive: words = [L("Archiving finished helpers"), L("Went through this chat's helpers"), L("Could not archive helpers")]
        case .helpersRestore: words = [L("Restoring helpers"), L("Went through this chat's helpers"), L("Could not restore helpers")]
        case .helpersDelete: words = [L("Deleting helpers"), L("Went through this chat's helpers"), L("Could not delete helpers")]
        case .loadTools: words = [L("Loading \(object)"), L("Loaded \(object)"), L("Could not load \(object)")]
        }
        return words[tool.state == .done ? 1 : tool.state == .failed ? 2 : 0]
    }
}
