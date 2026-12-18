import TingCore

extension WidgetDefinition.Source {
    /// Settings and the resident enforce the same subset of the micro-app contract.
    public func validate(_ app: MicroApp) throws {
        guard app.id == micro else {
            throw WidgetError("micro: expected \(micro), got \(app.id)")
        }
        guard app.input == .none, app.requiredContext.isEmpty, !app.readsClipboardHistory,
              app.tools.isEmpty, !app.sendsInput, !app.output.targets.contains(.clipboard) else {
            throw WidgetError("widget runs require input: none, no context, clipboard, tools or app output")
        }
        if isStream {
            guard app.steps.count == 1, let step = app.steps.first, step.runsProgram,
                  step.stdin == nil, step.env.isEmpty, step.timeLimit == nil, !step.stream,
                  step.params.isEmpty, app.params.isEmpty else {
                throw WidgetError("stream needs one command, python or swift step without parameters, stdin, env, step timeout or pipeline streaming")
            }
            return
        }
        if let param = app.params.first(where: { $0.required }) {
            throw WidgetError("widget parameter \(param.name) needs required: false and a default in the micro-app")
        }
        // allSteps includes nested library calls. Check the whole pipeline before running any step.
        for step in app.allSteps {
            switch step.action {
            case .text, .json, .command, .python, .swift: break
            case .call(let library):
                guard library.tools.isEmpty else { throw WidgetError("widget libraries cannot declare tools") }
            case .url(let request):
                guard ["GET", "HEAD"].contains(request.method), request.body == nil else {
                    throw WidgetError("only GET and HEAD without a body are supported")
                }
            default: throw WidgetError("unsupported widget step: \(step.kind.rawValue)")
            }
            for variable in step.templates.flatMap(\.variables) {
                switch variable {
                case .input, .step, .param: break
                default: throw WidgetError("unsupported widget variable: \(variable)")
                }
            }
        }
    }
}
