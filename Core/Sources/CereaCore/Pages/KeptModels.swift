#if os(macOS) || os(Linux)
import Foundation

/// The page models that outlive their page: what is being uploaded or typed stays while the user is
/// elsewhere, and goes with the account.
extension PageContext {
    public func keep<Model: AnyObject>(_ name: String, _ make: () -> Model) -> Model {
        if let found = kept(name) as? Model { return found }
        let made = make()
        keep(made, as: name)
        return made
    }

    public func project(_ id: String, name: String = "") -> ProjectModel {
        keep("project." + id) { ProjectModel(self, id: id, name: name) }
    }
    public func projectFiles(_ id: String) -> ProjectFilesModel {
        keep("project.files." + id) { ProjectFilesModel(self, project: id) }
    }
    public func projectNotes(_ id: String) -> ProjectNotesModel {
        keep("project.notes." + id) { ProjectNotesModel(self, project: id) }
    }

    /// A project that was deleted: nothing of it is kept.
    func forgetProject(_ id: String) {
        for name in ["project.", "project.files.", "project.notes."] { forget(name + id) }
    }
}
#endif
