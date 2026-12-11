import Foundation

extension Engine {
    /// Changes a clean set aside and never put back (crash, force-quit, restart). On a tree with no tracked edits they come
    /// back and this returns true; with newer edits they stay saved, since applying over those could leave conflict markers.
    /// Returns false when nothing is waiting. Call only while no run is underway, or a live run's changes come back mid-clean.
    public func recoverAside(_ repo: String) async throws -> Bool {
        await logLeftoverKeeps(repo)
        guard let sha = try? await git(repo, ["rev-parse", "--verify", "--quiet", Self.asideRef]), !sha.isEmpty else { return false }
        guard try await git(repo, Self.trackedChanges).isEmpty else {
            throw Failure(String(localized: "Uncommitted changes from a clean that was cut short are saved under \(Self.asideRef). Commit or discard your newer edits and check again to get them back, or run \("git stash apply \(Self.asideRef)") in the repository."))
        }
        try await putBack(repo)
        return true
    }
}
