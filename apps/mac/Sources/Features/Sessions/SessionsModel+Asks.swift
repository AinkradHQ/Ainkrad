import Foundation

/// What this window remembers about a request, by session and request.
extension SessionsModel {
    /// Request ids are counted per session ("ask-1" in each), so both name one.
    static func askKey(_ session: String, _ ask: String) -> String { "\(session)/\(ask)" }

    /// The end of the plan that `ask` of the open session waits on was on screen.
    func sawPlanEnd(of ask: String) {
        if let selection { readPlans.insert(Self.askKey(selection, ask)) }
    }
}
