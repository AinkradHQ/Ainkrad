import AinkradKit

extension DecisionsModel {
    /// An option's own line. A machine's starts with how it stands to the tools the session's project needs: Core
    /// doesn't send what a machine lacks, so it is worked out here, from today's tools and needs. Only while that
    /// agrees with what Core recorded: a tool installed or a need edited since would contradict the reason beside it.
    func note(_ option: Components.Schemas.DecisionCandidate, of decision: CoreDecision) -> String {
        let recorded = option.scores?.first { $0.name == "has_tools" }?.value
        guard decision.kind == DecisionWords.machine, option.rejected == nil,
            let session = decision.subject.flatMap({ stores.sessions[$0] }),
            let needs = stores.projects[session.projectId]?.toolNeeds, let tools = stores.runners[option.id]?.tools,
            let standing = MachineTools.standing(needs, tools: tools),
            recorded.map({ ($0 == 1) == MachineTools.lacks(needs, tools: tools).isEmpty }) ?? true
        else { return DecisionWords.note(option, kind: decision.kind) }
        var rest = option
        // The words in front already say it, with the tools' names.
        rest.scores = option.scores?.filter { $0.name != "has_tools" }
        return [standing, DecisionWords.note(rest, kind: decision.kind)].filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
