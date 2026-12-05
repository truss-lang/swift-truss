public final class SourcePrinter: AST.Visitor {
    private final class State {
        var text = ""
        var indent = 0
        func write(_ s: String) {
            text += s
        }

        func indentPrefix() -> String {
            String(repeating: "    ", count: indent)
        }
    }

    private let state = State()

    public func print(_ node: AST.AstNode) -> String {
        visit(node)
        while state.text.hasPrefix("\n") {
            state.text.removeFirst()
        }
        return state.text
    }

    private func beginLine() {
        state.write("\n" + state.indentPrefix())
    }

    private func printStatements(_ statements: [AST.Statement]) {
        for statement in statements {
            beginLine()
            visit(statement)
        }
    }

    private func appendBlock(_ statements: [AST.Statement]) {
        if statements.isEmpty {
            state.write(" {}")
        } else {
            state.write(" {")
            state.indent += 1
            printStatements(statements)
            state.indent -= 1
            beginLine()
            state.write("}")
        }
    }

    private func appendClosureBody(_ statements: [AST.Statement]) {
        if statements.isEmpty {
            state.write(" }")
            return
        }
        state.indent += 1
        printStatements(statements)
        state.indent -= 1
        beginLine()
        state.write("}")
    }

    private func blockHeader(_ header: String, _ statements: [AST.Statement]) {
        state.write(header)
        appendBlock(statements)
    }

    private func render(_ node: AST.AstNode) -> String {
        let saved = state.text
        state.text = ""
        visit(node)
        let result = state.text
        state.text = saved
        return result
    }

    private func encodeString(_ value: String) -> String {
        var result = ""
        for ch in value {
            switch ch {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            case "\0": result += "\\0"
            default: result.append(ch)
            }
        }
        return result
    }

    private func modifiersText(_ modifiers: [AST.Modifier]) -> String {
        modifiers.map(\.kind.sourceText).joined(separator: " ")
    }

    private func attributesText(_ attributes: [AST.Attribute]) -> String {
        attributes.map { attribute in
            var parts: [String] = []
            if !attribute.arguments.isEmpty {
                parts.append(
                    "("
                        + attribute.arguments.map { $0.map(\.value).joined(separator: " ") }
                        .joined(separator: ", ") + ")"
                )
            }
            if !attribute.labeledArguments.isEmpty {
                let sorted = attribute.labeledArguments.sorted { $0.key.pos.pos < $1.key.pos.pos }
                let labeled = sorted.map {
                    "\($0.key.value): \($0.value.map(\.value).joined(separator: " "))"
                }.joined(separator: ", ")
                parts.append("(" + labeled + ")")
            }
            return "#[" + attribute.name.value + parts.joined() + "]"
        }.joined(separator: " ")
    }

    private func annotations(_ modifiers: [AST.Modifier], _ attributes: [AST.Attribute]) -> String {
        var text = attributesText(attributes)
        if !modifiers.isEmpty {
            if !text.isEmpty {
                text += " "
            }
            text += modifiersText(modifiers)
        }
        if !text.isEmpty {
            text += " "
        }
        return text
    }

    private func genericDeclText(_ genericDecl: AST.GenericDecl) -> String {
        "<"
            + genericDecl.generics.map { generic in
                var text = ""
                if generic.eachToken != nil {
                    text += "each "
                }
                text += generic.name.value
                if let constraint = generic.constraint {
                    text += ": " + render(constraint)
                }
                return text
            }.joined(separator: ", ") + ">"
    }

    private func parameterText(_ parameter: AST.FunctionDecl.Parameter) -> String {
        var text = ""
        if let label = parameter.label {
            if label.value != parameter.name.value {
                text += label.value + " "
            }
        } else {
            text += "_ "
        }
        text += parameter.name.value
        if let type = parameter.typeExpression {
            text += ": " + render(type)
        }
        if let defaultValue = parameter.defaultValue {
            text += " = " + render(defaultValue)
        }
        return text
    }

    private func parametersText(
        _ parameters: [AST.FunctionDecl.Parameter], vararg: Bool = false
    ) -> String {
        var text = "("
        for (index, parameter) in parameters.enumerated() {
            if index > 0 {
                text += ", "
            }
            text += parameterText(parameter)
            if vararg, index == parameters.count - 1 {
                text += "..."
            }
        }
        text += ")"
        return text
    }

    private func throwsClauseText(_ throwsClause: AST.ThrowsClause) -> String {
        if let types = throwsClause.types {
            return "throws(" + types.map { render($0) }.joined(separator: ", ") + ")"
        }
        return "throws"
    }

    private func whereClauseText(_ requirements: [AST.WhereRequirement]) -> String {
        " where "
            + requirements.map { requirement in
                var text = render(requirement.left)
                switch requirement.constraint {
                case let .Conformance(expression): text += ": " + render(expression)
                case let .Equality(expression): text += " == " + render(expression)
                }
                return text
            }.joined(separator: ", ")
    }

    @discardableResult
    public override func visitProgram(_ program: AST.Program, additional: Any? = nil) -> Any? {
        for (index, statement) in program.statements.enumerated() {
            if index > 0 {
                state.write("\n")
            }
            beginLine()
            visit(statement)
        }
        return nil
    }

    @discardableResult
    public override func visitGenericDecl(_ genericDecl: AST.GenericDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(genericDeclText(genericDecl))
        return nil
    }

    @discardableResult
    public override func visitGenericParameter(
        _ genericParameter: AST.GenericParameter, additional: Any? = nil
    ) -> Any? {
        if genericParameter.eachToken != nil {
            state.write("each ")
        }
        state.write(genericParameter.name.value)
        if let constraint = genericParameter.constraint {
            state.write(": ")
            visit(constraint)
        }
        return nil
    }

    @discardableResult
    public override func visitEmptyStatement(
        _ emptyStatement: AST.EmptyStatement, additional: Any? = nil
    ) -> Any? {
        state.write(emptyStatement.token.value)
        return nil
    }

    @discardableResult
    public override func visitErrorExpressionStatement(
        _ errorStatement: AST.ErrorExpressionStatement, additional: Any? = nil
    ) -> Any? {
        state.write("<error>")
        return nil
    }

    @discardableResult
    public override func visitImport(_ importStatement: AST.Import, additional: Any? = nil) -> Any? {
        state.write("import ")
        writeImportNode(importStatement.node)
        return nil
    }

    @discardableResult
    public override func visitOperatorImport(
        _ operatorImport: AST.OperatorImport, additional: Any? = nil
    ) -> Any? {
        state.write("import operator ")
        writeImportNode(operatorImport.node)
        return nil
    }

    private func writeImportNode(_ node: AST.ImportNode) {
        switch node {
        case let .Name(token), let .Self_(token):
            state.write(token.value)
        case let .Alias(token, alias):
            state.write(token.value + " as " + alias.value)
        case let .Member(token, sub):
            state.write(token.value + ".")
            writeImportNode(sub)
        case .Wildcard:
            state.write("*")
        case let .List(items):
            state.write("{")
            for (index, item) in items.enumerated() {
                if index > 0 {
                    state.write(", ")
                }
                writeImportNode(item)
            }
            state.write("}")
        }
    }

    @discardableResult
    public override func visitExternDecl(_ externDecl: AST.ExternDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(annotations(externDecl.modifiers, externDecl.attributes))
        state.write("extern " + externDecl.convention.value)
        switch externDecl.body {
        case let .Block(statements):
            appendBlock(statements)
        case let .Declaration(decl):
            state.write(" ")
            visit(decl)
        }
        return nil
    }

    @discardableResult
    public override func visitExpressionStatement(
        _ expressionStatement: AST.ExpressionStatement, additional: Any? = nil
    ) -> Any? {
        visit(expressionStatement.expression)
        return nil
    }

    @discardableResult
    public override func visitTypeAliasDecl(
        _ typeAliasDecl: AST.TypeAliasDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(typeAliasDecl.modifiers, typeAliasDecl.attributes))
        state.write("typealias " + typeAliasDecl.name.value + " = ")
        visit(typeAliasDecl.typeExpression)
        return nil
    }

    @discardableResult
    public override func visitModuleDecl(_ moduleDecl: AST.ModuleDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(annotations(moduleDecl.modifiers, moduleDecl.attributes))
        state.write("module " + moduleDecl.name.value)
        appendBlock(moduleDecl.body)
        return nil
    }

    @discardableResult
    public override func visitOperatorDecl(
        _ operatorDecl: AST.OperatorDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(operatorDecl.modifiers, operatorDecl.attributes))
        switch operatorDecl.kind {
        case let .Infix(token), let .Prefix(token), let .Postfix(token):
            state.write(token.value)
        }
        state.write(" operator " + operatorDecl.name.value)
        if let group = operatorDecl.group {
            state.write(": ")
            visit(group)
        }
        return nil
    }

    @discardableResult
    public override func visitPrecedenceGroupDecl(
        _ precedenceGroupDecl: AST.PrecedenceGroupDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(precedenceGroupDecl.modifiers, precedenceGroupDecl.attributes))
        state.write("precedencegroup " + precedenceGroupDecl.name.value + " {")
        state.indent += 1
        for expression in precedenceGroupDecl.higherThan {
            beginLine()
            state.write("higherThan: " + render(expression))
        }
        for expression in precedenceGroupDecl.lowerThan {
            beginLine()
            state.write("lowerThan: " + render(expression))
        }
        if precedenceGroupDecl.associativityToken != nil {
            beginLine()
            state.write("associativity: ")
            switch precedenceGroupDecl.associativity {
            case .Left: state.write("left")
            case .Right: state.write("right")
            case .None: state.write("none")
            }
        }
        if precedenceGroupDecl.assignmentToken != nil {
            beginLine()
            state.write("assignment: " + (precedenceGroupDecl.assignment ? "true" : "false"))
        }
        state.indent -= 1
        beginLine()
        state.write("}")
        return nil
    }

    private func typeDeclHeader(
        _ keyword: String, _ name: Token, _ genericDecl: AST.GenericDecl?,
        _ conformances: [AST.Expression], _ whereClause: [AST.WhereRequirement]?
    ) {
        state.write(keyword + " " + name.value)
        if let genericDecl {
            state.write(genericDeclText(genericDecl))
        }
        if !conformances.isEmpty {
            state.write(": " + conformances.map { render($0) }.joined(separator: ", "))
        }
        if let whereClause {
            state.write(whereClauseText(whereClause))
        }
    }

    @discardableResult
    public override func visitStructDecl(_ structDecl: AST.StructDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(annotations(structDecl.modifiers, structDecl.attributes))
        typeDeclHeader(
            "struct", structDecl.name, structDecl.genericDecl, structDecl.conformances,
            structDecl.whereClause
        )
        appendBlock(structDecl.body)
        return nil
    }

    @discardableResult
    public override func visitClassDecl(_ classDecl: AST.ClassDecl, additional: Any? = nil) -> Any? {
        state.write(annotations(classDecl.modifiers, classDecl.attributes))
        typeDeclHeader(
            "class", classDecl.name, classDecl.genericDecl, classDecl.inheritanceClauses,
            classDecl.whereClause
        )
        appendBlock(classDecl.body)
        return nil
    }

    @discardableResult
    public override func visitActorDecl(_ actorDecl: AST.ActorDecl, additional: Any? = nil) -> Any? {
        state.write(annotations(actorDecl.modifiers, actorDecl.attributes))
        typeDeclHeader(
            "actor", actorDecl.name, actorDecl.genericDecl, actorDecl.conformances,
            actorDecl.whereClause
        )
        appendBlock(actorDecl.body)
        return nil
    }

    @discardableResult
    public override func visitProtocolDecl(_ protocolDecl: AST.ProtocolDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(annotations(protocolDecl.modifiers, protocolDecl.attributes))
        typeDeclHeader(
            "protocol", protocolDecl.name, protocolDecl.genericDecl, protocolDecl.conformances,
            protocolDecl.whereClause
        )
        appendBlock(protocolDecl.body)
        return nil
    }

    @discardableResult
    public override func visitExtensionDecl(
        _ extensionDecl: AST.ExtensionDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(extensionDecl.modifiers, extensionDecl.attributes))
        state.write("extension ")
        visit(extensionDecl.base)
        if !extensionDecl.conformances.isEmpty {
            state.write(
                ": " + extensionDecl.conformances.map { render($0) }.joined(separator: ", ")
            )
        }
        appendBlock(extensionDecl.body)
        return nil
    }

    @discardableResult
    public override func visitEnumDecl(_ enumDecl: AST.EnumDecl, additional: Any? = nil) -> Any? {
        state.write(annotations(enumDecl.modifiers, enumDecl.attributes))
        typeDeclHeader(
            "enum", enumDecl.name, enumDecl.genericDecl, enumDecl.conformances, enumDecl.whereClause
        )
        appendBlock(enumDecl.body)
        return nil
    }

    @discardableResult
    public override func visitEnumCaseDecl(
        _ enumCaseDecl: AST.EnumCaseDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(enumCaseDecl.modifiers, enumCaseDecl.attributes))
        state.write("case ")
        for (index, element) in enumCaseDecl.elements.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            state.write(element.name.value)
            if !element.associatedValues.isEmpty {
                state.write("(")
                for (valueIndex, associatedValue) in element.associatedValues.enumerated() {
                    if valueIndex > 0 {
                        state.write(", ")
                    }
                    if let label = associatedValue.label {
                        state.write(label.value + ": ")
                    }
                    visit(associatedValue.typeExpression)
                }
                state.write(")")
            }
            if let rawValue = element.rawValue {
                state.write(" = ")
                visit(rawValue)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitInitDecl(_ initDecl: AST.InitDecl, additional: Any? = nil) -> Any? {
        state.write(annotations(initDecl.modifiers, initDecl.attributes))
        state.write("init")
        if initDecl.optionalToken != nil {
            state.write("?")
        }
        if let genericDecl = initDecl.genericDecl {
            state.write(genericDeclText(genericDecl))
        }
        state.write(parametersText(initDecl.parameters))
        if initDecl.asyncToken != nil {
            state.write(" async")
        }
        if let throwsClause = initDecl.throwsClause {
            state.write(" ")
            state.write(throwsClauseText(throwsClause))
        }
        if let body = initDecl.body {
            appendBlock(body)
        }
        return nil
    }

    @discardableResult
    public override func visitDeinitDecl(_ deinitDecl: AST.DeinitDecl, additional: Any? = nil)
        -> Any?
    {
        state.write(annotations(deinitDecl.modifiers, deinitDecl.attributes))
        state.write("deinit")
        appendBlock(deinitDecl.body)
        return nil
    }

    @discardableResult
    public override func visitFunctionDecl(
        _ functionDecl: AST.FunctionDecl, additional: Any? = nil
    ) -> Any? {
        let attributes = attributesText(functionDecl.attributes)
        let modifiers = modifiersText(functionDecl.modifiers)
        if !attributes.isEmpty {
            state.write(attributes)
            state.write("\n")
            state.write(state.indentPrefix())
            if !modifiers.isEmpty {
                state.write(modifiers + " ")
            }
        } else if !modifiers.isEmpty {
            state.write(modifiers + " ")
        }
        state.write("func " + functionDecl.name.value)
        if let genericDecl = functionDecl.genericDecl {
            state.write(genericDeclText(genericDecl))
        }
        state.write(
            parametersText(functionDecl.parameters, vararg: functionDecl.varargToken != nil)
        )
        if functionDecl.asyncToken != nil {
            state.write(" async")
        }
        if let throwsClause = functionDecl.throwsClause {
            state.write(" ")
            state.write(throwsClauseText(throwsClause))
        }
        if let returnTypeExpression = functionDecl.returnTypeExpression {
            state.write(" -> ")
            visit(returnTypeExpression)
        }
        printContracts(functionDecl.contracts)
        printTacticBlock(functionDecl.proofBody)
        switch functionDecl.body {
        case let .Block(statements):
            appendBlock(statements)
        case let .Expression(expression):
            state.write(" = ")
            visit(expression)
        case nil:
            break
        }
        return nil
    }

    @discardableResult
    public override func visitVariableDecl(
        _ variableDecl: AST.VariableDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(variableDecl.modifiers, variableDecl.attributes))
        if variableDecl.asyncToken != nil {
            state.write("async ")
        }
        state.write(variableDecl.token.value)
        state.write(" " + variableDecl.name.value)
        if let typeExpression = variableDecl.typeExpression {
            state.write(": ")
            visit(typeExpression)
        }
        if let initializer = variableDecl.initializer {
            state.write(" = ")
            visit(initializer)
        }
        if !variableDecl.accessors.isEmpty {
            state.write(" {")
            state.indent += 1
            for accessor in variableDecl.accessors {
                beginLine()
                visitAccessor(accessor, additional: additional)
            }
            state.indent -= 1
            beginLine()
            state.write("}")
        }
        return nil
    }

    @discardableResult
    public override func visitReturn(_ ret: AST.Return, additional: Any? = nil) -> Any? {
        state.write("return")
        if let value = ret.value {
            state.write(" ")
            visit(value)
        }
        return nil
    }

    @discardableResult
    public override func visitThrow(_ throwStatement: AST.Throw, additional: Any? = nil) -> Any? {
        state.write("throw ")
        visit(throwStatement.expression)
        return nil
    }

    @discardableResult
    public override func visitWhile(_ whileStatement: AST.While, additional: Any? = nil) -> Any? {
        state.write("while ")
        visit(whileStatement.condition)
        for inv in whileStatement.invariants {
            state.write(" invariant ")
            visit(inv.expression)
        }
        printDecreases(whileStatement.decreases)
        appendBlock(whileStatement.body)
        return nil
    }

    @discardableResult
    public override func visitLoop(_ loopStatement: AST.Loop, additional: Any? = nil) -> Any? {
        state.write("loop")
        for inv in loopStatement.invariants {
            state.write(" invariant ")
            visit(inv.expression)
        }
        printDecreases(loopStatement.decreases)
        appendBlock(loopStatement.body)
        return nil
    }

    @discardableResult
    public override func visitRepeatWhile(_ repeatWhile: AST.RepeatWhile, additional: Any? = nil)
        -> Any?
    {
        state.write("repeat")
        appendBlock(repeatWhile.body)
        state.write(" while ")
        visit(repeatWhile.condition)
        for inv in repeatWhile.invariants {
            state.write(" invariant ")
            visit(inv.expression)
        }
        printDecreases(repeatWhile.decreases)
        return nil
    }

    @discardableResult
    public override func visitGuard(_ guardStatement: AST.Guard, additional: Any? = nil) -> Any? {
        state.write("guard ")
        visit(guardStatement.condition)
        state.write(" else")
        appendBlock(guardStatement.body)
        return nil
    }

    @discardableResult
    public override func visitFor(_ forStatement: AST.For, additional: Any? = nil) -> Any? {
        state.write("for")
        if forStatement.asyncToken != nil {
            state.write(" await")
        }
        if forStatement.caseToken != nil {
            state.write(" case")
        }
        state.write(" ")
        visit(forStatement.pattern)
        state.write(" in ")
        visit(forStatement.sequence)
        if let whereClause = forStatement.whereClause {
            state.write(" where ")
            visit(whereClause)
        }
        appendBlock(forStatement.body)
        return nil
    }

    @discardableResult
    public override func visitDefer(_ deferStatement: AST.Defer, additional: Any? = nil) -> Any? {
        state.write("defer")
        appendBlock(deferStatement.body)
        return nil
    }

    @discardableResult
    public override func visitAsm(_ asmStatement: AST.Asm, additional: Any? = nil) -> Any? {
        state.write("asm { ")
        for (index, template) in asmStatement.templates.enumerated() {
            if index > 0 {
                state.write(" ")
            }
            visit(template)
        }
        if !asmStatement.bindings.isEmpty {
            state.write(" : ")
            for (index, binding) in asmStatement.bindings.enumerated() {
                if index > 0 {
                    state.write(", ")
                }
                state.write(binding.name.value + " = " + binding.kind.value + "(")
                state.write(binding.constraint.value + ")")
                if let local = binding.local {
                    state.write(" " + local.value)
                }
            }
        }
        if !asmStatement.options.isEmpty {
            state.write(" : " + asmStatement.options.map(\.value).joined(separator: " "))
        }
        state.write(" }")
        return nil
    }

    @discardableResult
    public override func visitBreak(_ breakStatement: AST.Break, additional: Any? = nil) -> Any? {
        state.write("break")
        if let label = breakStatement.label {
            state.write(" " + label.value)
        }
        return nil
    }

    @discardableResult
    public override func visitContinue(_ continueStatement: AST.Continue, additional: Any? = nil)
        -> Any?
    {
        state.write("continue")
        if let label = continueStatement.label {
            state.write(" " + label.value)
        }
        return nil
    }

    @discardableResult
    public override func visitGoto(_ gotoStatement: AST.Goto, additional: Any? = nil) -> Any? {
        state.write("goto " + gotoStatement.label.value)
        return nil
    }

    @discardableResult
    public override func visitLabeledStatement(
        _ labeledStatement: AST.LabeledStatement, additional: Any? = nil
    ) -> Any? {
        state.write(labeledStatement.label.value + ": ")
        visit(labeledStatement.body)
        return nil
    }

    @discardableResult
    public override func visitAccessor(_ accessor: AST.Accessor, additional: Any? = nil) -> Any? {
        var text = annotations(accessor.modifiers, accessor.attributes)
        switch accessor.kind {
        case .Get: text += "get"
        case .Set: text += "set"
        case .WillSet: text += "willSet"
        case .DidSet: text += "didSet"
        }
        if let parameterName = accessor.parameterName {
            text += "(\(parameterName.value))"
        }
        switch accessor.body {
        case let .Block(statements):
            blockHeader(text, statements)
        case let .Expression(expression):
            state.write(text + " = ")
            visit(expression)
        }
        return nil
    }

    @discardableResult
    public override func visitSubscriptDecl(
        _ subscriptDecl: AST.SubscriptDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(subscriptDecl.modifiers, subscriptDecl.attributes))
        state.write("subscript")
        if let genericDecl = subscriptDecl.genericDecl {
            state.write(genericDeclText(genericDecl))
        }
        state.write(parametersText(subscriptDecl.parameters))
        if subscriptDecl.asyncToken != nil {
            state.write(" async")
        }
        if let throwsClause = subscriptDecl.throwsClause {
            state.write(" ")
            state.write(throwsClauseText(throwsClause))
        }
        state.write(" -> ")
        visit(subscriptDecl.returnType)
        if !subscriptDecl.accessors.isEmpty {
            state.write(" {")
            state.indent += 1
            for accessor in subscriptDecl.accessors {
                beginLine()
                visitAccessor(accessor, additional: additional)
            }
            state.indent -= 1
            beginLine()
            state.write("}")
        }
        return nil
    }

    @discardableResult
    public override func visitAssociatedTypeDecl(
        _ associatedTypeDecl: AST.AssociatedTypeDecl, additional: Any? = nil
    ) -> Any? {
        state.write(annotations(associatedTypeDecl.modifiers, associatedTypeDecl.attributes))
        state.write("associatedtype " + associatedTypeDecl.name.value)
        if let constraint = associatedTypeDecl.constraint {
            state.write(": ")
            visit(constraint)
        }
        if let whereClause = associatedTypeDecl.whereClause {
            state.write(whereClauseText(whereClause))
        }
        return nil
    }

    @discardableResult
    public override func visitErrorExpression(
        _ errorExpression: AST.ErrorExpression, additional: Any? = nil
    ) -> Any? {
        state.write("<error>")
        return nil
    }

    @discardableResult
    public override func visitParenthetical(
        _ parentheticalExpression: AST.Parenthetical, additional: Any? = nil
    ) -> Any? {
        state.write("(")
        visit(parentheticalExpression.inner)
        state.write(")")
        return nil
    }

    @discardableResult
    public override func visitVariable(_ variable: AST.Variable, additional: Any? = nil) -> Any? {
        state.write(variable.name.value)
        return nil
    }

    @discardableResult
    public override func visitGenericApplication(
        _ genericApplication: AST.GenericApplication, additional: Any? = nil
    ) -> Any? {
        visit(genericApplication.base)
        state.write("<")
        for (index, argument) in genericApplication.genericArguments.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            visit(argument)
        }
        state.write(">")
        return nil
    }

    @discardableResult
    public override func visitIntegerLiteral(
        _ integerLiteral: AST.IntegerLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(integerLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitFloatLiteral(
        _ floatLiteral: AST.FloatLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(floatLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitStringLiteral(
        _ stringLiteral: AST.StringLiteral, additional: Any? = nil
    ) -> Any? {
        if stringLiteral.token.isRaw {
            state.write("#\"" + stringLiteral.token.value + "\"#")
        } else {
            state.write("\"" + encodeString(stringLiteral.token.value) + "\"")
        }
        return nil
    }

    @discardableResult
    public override func visitCharLiteral(
        _ charLiteral: AST.CharLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(charLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitBoolLiteral(
        _ boolLiteral: AST.BoolLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(boolLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitNullLiteral(
        _ nullLiteral: AST.NullLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(nullLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitNullptrLiteral(
        _ nullptrLiteral: AST.NullptrLiteral, additional: Any? = nil
    ) -> Any? {
        state.write(nullptrLiteral.token.value)
        return nil
    }

    @discardableResult
    public override func visitVoidLiteral(
        _ voidLiteral: AST.VoidLiteral, additional: Any? = nil
    ) -> Any? {
        state.write("()")
        return nil
    }

    @discardableResult
    public override func visitIf(_ ifExpression: AST.If, additional: Any? = nil) -> Any? {
        state.write("if ")
        visit(ifExpression.condition)
        appendBlock(ifExpression.then)
        if let elseKind = ifExpression.elseKind {
            switch elseKind {
            case let .Block(statements):
                state.write(" else")
                appendBlock(statements)
            case let .If(elseIfExpression):
                state.write(" else ")
                visitIf(elseIfExpression, additional: additional)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitMatch(_ matchExpression: AST.Match, additional: Any? = nil) -> Any? {
        state.write("match ")
        visit(matchExpression.subject)
        state.write(" {")
        state.indent += 1
        for matchCase in matchExpression.cases {
            beginLine()
            for (index, pattern) in matchCase.patterns.enumerated() {
                if index > 0 {
                    state.write(", ")
                }
                visit(pattern)
            }
            if let whereCondition = matchCase.whereCondition {
                state.write(" where ")
                visit(whereCondition)
            }
            state.write(" =>")
            appendBlock(matchCase.body)
        }
        state.indent -= 1
        beginLine()
        state.write("}")
        return nil
    }

    @discardableResult
    public override func visitDo(_ doExpression: AST.Do, additional: Any? = nil) -> Any? {
        state.write("do")
        appendBlock(doExpression.body)
        for catchClause in doExpression.catches {
            state.write(" catch")
            if let pattern = catchClause.pattern {
                state.write(" ")
                visit(pattern)
            }
            if let whereCondition = catchClause.whereCondition {
                state.write(" where ")
                visit(whereCondition)
            }
            appendBlock(catchClause.body)
        }
        if let finallyBody = doExpression.finallyBody {
            state.write(" finally")
            appendBlock(finallyBody)
        }
        return nil
    }

    @discardableResult
    public override func visitCall(_ call: AST.Call, additional: Any? = nil) -> Any? {
        writePostfixBase(call.callee)
        state.write("(")
        for (index, argument) in call.arguments.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            if let label = argument.label {
                state.write(label.value + ": ")
            }
            visit(argument.value)
        }
        state.write(")")
        for (label, closure) in call.trailingClosures {
            state.write(" ")
            if let label {
                state.write(label.value + ":")
            }
            visitClosure(closure, additional: additional)
        }
        if let inPlace = call.inPlace {
            state.write(" in ")
            visit(inPlace)
        }
        return nil
    }

    @discardableResult
    public override func visitMemberAccess(
        _ memberAccess: AST.MemberAccess, additional: Any? = nil
    ) -> Any? {
        writePostfixBase(memberAccess.object)
        state.write(memberAccess.token.value)
        state.write(memberAccess.member.value)
        return nil
    }

    @discardableResult
    public override func visitSelfType(
        _ selfTypeExpression: AST.SelfType, additional: Any? = nil
    ) -> Any? {
        state.write("Self")
        return nil
    }

    @discardableResult
    public override func visitSelfExpression(
        _ selfExpression: AST.SelfExpression, additional: Any? = nil
    ) -> Any? {
        state.write("self")
        return nil
    }

    @discardableResult
    public override func visitSuperExpression(
        _ superExpression: AST.SuperExpression, additional: Any? = nil
    ) -> Any? {
        state.write("super")
        return nil
    }

    @discardableResult
    public override func visitImplicitMemberAccess(
        _ implicitMemberAccess: AST.ImplicitMemberAccess, additional: Any? = nil
    ) -> Any? {
        state.write("." + implicitMemberAccess.name.value)
        return nil
    }

    @discardableResult
    public override func visitClosure(_ closure: AST.Closure, additional: Any? = nil) -> Any? {
        state.write("{")
        if let signature = closure.signature {
            state.write(" ")
            if !signature.captureList.isEmpty {
                let items = signature.captureList.map { item in
                    var text = render(item.expr)
                    if let specifier = item.specifier {
                        text = specifier.value + " " + text
                    }
                    return text
                }.joined(separator: ", ")
                state.write("[" + items + "] ")
            }
            if !signature.parameters.isEmpty {
                state.write(parametersText(signature.parameters) + " ")
            }
            if signature.asyncToken != nil {
                state.write("async ")
            }
            if let throwsClause = signature.throwsClause {
                state.write(throwsClauseText(throwsClause) + " ")
            }
            if let returnType = signature.returnType {
                state.write("-> ")
                visit(returnType)
                state.write(" ")
            }
            state.write("in")
        }
        if closure.body.count == 1, let statement = closure.body.first as? AST.ExpressionStatement {
            state.write(" ")
            visit(statement.expression)
            state.write(" }")
        } else {
            appendClosureBody(closure.body)
        }
        return nil
    }

    @discardableResult
    public override func visitClosureType(
        _ closureType: AST.ClosureType, additional: Any? = nil
    ) -> Any? {
        state.write("(")
        for (index, parameter) in closureType.parameters.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            if let label = parameter.label {
                state.write(label.value)
                state.write(": ")
            }
            visit(parameter.type)
        }
        state.write(")")
        if closureType.asyncToken != nil {
            state.write(" async")
        }
        if let throwsClause = closureType.throwsClause {
            state.write(" ")
            state.write(throwsClauseText(throwsClause))
        }
        state.write(" -> ")
        visit(closureType.returnType)
        return nil
    }

    @discardableResult
    public override func visitFunctionType(
        _ functionType: AST.FunctionType, additional: Any? = nil
    ) -> Any? {
        state.write("func(")
        for (index, parameter) in functionType.parameters.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            if let label = parameter.label {
                state.write(label.value)
                state.write(": ")
            }
            visit(parameter.type)
        }
        state.write(")")
        if functionType.asyncToken != nil {
            state.write(" async")
        }
        if let throwsClause = functionType.throwsClause {
            state.write(" ")
            state.write(throwsClauseText(throwsClause))
        }
        state.write(" -> ")
        visit(functionType.returnType)
        return nil
    }

    @discardableResult
    public override func visitOptionalType(_ optionalType: AST.OptionalType, additional: Any? = nil)
        -> Any?
    {
        visit(optionalType.wrappedType)
        state.write("?")
        return nil
    }

    @discardableResult
    public override func visitPointerType(_ pointerType: AST.PointerType, additional: Any? = nil)
        -> Any?
    {
        visit(pointerType.wrappedType)
        state.write(pointerType.isNonnull ? "*!" : "*")
        return nil
    }

    @discardableResult
    public override func visitVariadicType(_ variadicType: AST.VariadicType, additional: Any? = nil)
        -> Any?
    {
        visit(variadicType.base)
        state.write("...")
        return nil
    }

    @discardableResult
    public override func visitSomeType(_ someType: AST.SomeType, additional: Any? = nil) -> Any? {
        state.write("some ")
        visit(someType.wrappedType)
        return nil
    }

    @discardableResult
    public override func visitAnyType(_ anyType: AST.AnyType, additional: Any? = nil) -> Any? {
        state.write("any ")
        visit(anyType.wrappedType)
        return nil
    }

    @discardableResult
    public override func visitProtocolCompositionType(
        _ protocolCompositionType: AST.ProtocolCompositionType, additional: Any? = nil
    ) -> Any? {
        for (index, type) in protocolCompositionType.types.enumerated() {
            if index > 0 {
                state.write(" & ")
            }
            visit(type)
        }
        return nil
    }

    @discardableResult
    public override func visitTuple(
        _ tupleExpression: AST.Tuple, additional: Any? = nil
    ) -> Any? {
        state.write("(")
        for (index, element) in tupleExpression.elements.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            if let label = element.label {
                state.write(label.value + ": ")
            }
            visit(element.value)
        }
        state.write(")")
        return nil
    }

    @discardableResult
    public override func visitIsPattern(_ isPattern: AST.IsPattern, additional: Any? = nil) -> Any? {
        state.write("is ")
        visit(isPattern.typeExpression)
        return nil
    }

    @discardableResult
    public override func visitAsPattern(_ asPattern: AST.AsPattern, additional: Any? = nil) -> Any? {
        visit(asPattern.pattern)
        state.write(" as ")
        visit(asPattern.typeExpression)
        return nil
    }

    @discardableResult
    public override func visitSequential(
        _ sequentialExpression: AST.Sequential, additional: Any? = nil
    ) -> Any? {
        let ops = sequentialExpression.ops
        let operands = sequentialExpression.operands
        if ops.isEmpty {
            for (index, operand) in operands.enumerated() {
                if index > 0 {
                    state.write(", ")
                }
                visit(operand)
            }
            return nil
        }
        var opIndex = 0
        var operandIndex = 0
        var lastWasOperand = false
        var lastWasPrefixOp = false
        while opIndex < ops.count || operandIndex < operands.count {
            let opPosition = opIndex < ops.count ? ops[opIndex].pos.pos : Int.max
            let operandPosition =
                operandIndex < operands.count
                    ? operands[operandIndex].sourceRange.start.offset : Int.max
            let emitOp: Bool = if lastWasOperand {
                opIndex < ops.count
            } else {
                opIndex < ops.count && opPosition < operandPosition
            }
            if emitOp {
                let token = ops[opIndex]
                opIndex += 1
                if lastWasOperand {
                    state.write(" " + token.value + " ")
                    lastWasPrefixOp = false
                } else {
                    if lastWasPrefixOp {
                        state.write(" ")
                    }
                    state.write(token.value)
                    lastWasPrefixOp = true
                }
                lastWasOperand = false
            } else {
                visit(operands[operandIndex])
                operandIndex += 1
                lastWasOperand = true
                lastWasPrefixOp = false
            }
        }
        return nil
    }

    @discardableResult
    public override func visitBinary(_ binary: AST.Binary, additional: Any? = nil) -> Any? {
        writeBinaryOperand(binary.left, in: binary, isRightOperand: false)
        state.write(" " + binary.operatorToken.value + " ")
        writeBinaryOperand(binary.right, in: binary, isRightOperand: true)
        return nil
    }

    private func writeBinaryOperand(
        _ expression: AST.Expression, in binary: AST.Binary, isRightOperand: Bool
    ) {
        if needsParentheses(expression, in: binary, isRightOperand: isRightOperand) {
            state.write("(")
            visit(expression)
            state.write(")")
        } else {
            visit(expression)
        }
    }

    private func needsParentheses(
        _ expression: AST.Expression, in binary: AST.Binary, isRightOperand: Bool
    ) -> Bool {
        guard let child = expression as? AST.Binary,
              let childPrecedence = child.precedence,
              let parentPrecedence = binary.precedence
        else {
            return false
        }
        if childPrecedence.rank < parentPrecedence.rank {
            return true
        }
        if childPrecedence.rank > parentPrecedence.rank {
            return false
        }
        if binary.isAssignment || child.isAssignment {
            return !isRightOperand
        }
        switch parentPrecedence.associativity {
        case .Left: return isRightOperand
        case .Right: return !isRightOperand
        case .None: return true
        }
    }

    private func writeParenthesized(_ expression: AST.Expression) {
        state.write("(")
        visit(expression)
        state.write(")")
    }

    private func writePostfixBase(_ expression: AST.Expression) {
        if expression is AST.Binary || expression is AST.Prefix
            || expression is AST.Dereference || expression is AST.AddressOf
        {
            writeParenthesized(expression)
        } else {
            visit(expression)
        }
    }

    private func writePostfixSeparator(_ expression: AST.Expression) {
        if expression is AST.Postfix || expression is AST.ForceUnwrap {
            state.write(" ")
        }
    }

    private func writePrefixOperand(_ expression: AST.Expression, after operatorValue: String) {
        if expression is AST.Binary {
            writeParenthesized(expression)
        } else if expression is AST.Prefix || expression is AST.Dereference
            || expression is AST.AddressOf
        {
            if !canConcatenatePrefixOperator(operatorValue, expression) {
                state.write(" ")
            }
            visit(expression)
        } else {
            visit(expression)
        }
    }

    private func canConcatenatePrefixOperator(
        _ operatorValue: String, _ operand: AST.Expression
    ) -> Bool {
        guard let operandOperator = leadingPrefixOperatorValue(of: operand) else {
            return false
        }
        return switch operatorValue {
        case "*": operandOperator.allSatisfy { $0 == "*" || $0 == "!" }
        case "&": operandOperator.first == "*" || operandOperator.first == "!"
        default: false
        }
    }

    private func leadingPrefixOperatorValue(of expression: AST.Expression) -> String? {
        switch expression {
        case let prefix as AST.Prefix: prefix.operatorToken.value
        case is AST.Dereference: "*"
        case is AST.AddressOf: "&"
        default: nil
        }
    }

    @discardableResult
    public override func visitPrefix(_ prefixExpression: AST.Prefix, additional: Any? = nil) -> Any? {
        state.write(prefixExpression.operatorToken.value)
        writePrefixOperand(prefixExpression.expression, after: prefixExpression.operatorToken.value)
        return nil
    }

    @discardableResult
    public override func visitPostfix(_ postfixExpression: AST.Postfix, additional: Any? = nil)
        -> Any?
    {
        writePostfixBase(postfixExpression.expression)
        writePostfixSeparator(postfixExpression.expression)
        state.write(postfixExpression.operatorToken.value)
        return nil
    }

    @discardableResult
    public override func visitDereference(
        _ dereference: AST.Dereference, additional: Any? = nil
    ) -> Any? {
        state.write("*")
        writePrefixOperand(dereference.expression, after: "*")
        return nil
    }

    @discardableResult
    public override func visitAddressOf(
        _ addressOf: AST.AddressOf, additional: Any? = nil
    ) -> Any? {
        state.write("&")
        writePrefixOperand(addressOf.expression, after: "&")
        return nil
    }

    @discardableResult
    public override func visitArrayLiteral(
        _ arrayLiteral: AST.ArrayLiteral, additional: Any? = nil
    ) -> Any? {
        state.write("[")
        for (index, element) in arrayLiteral.elements.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            visit(element)
        }
        state.write("]")
        return nil
    }

    @discardableResult
    public override func visitDictionaryLiteral(
        _ dictionaryLiteral: AST.DictionaryLiteral, additional: Any? = nil
    ) -> Any? {
        if dictionaryLiteral.entries.isEmpty {
            state.write("[:]")
            return nil
        }
        state.write("[")
        for (index, entry) in dictionaryLiteral.entries.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            visit(entry.key)
            state.write(": ")
            visit(entry.value)
        }
        state.write("]")
        return nil
    }

    @discardableResult
    public override func visitCast(
        _ castExpression: AST.Cast, additional: Any? = nil
    ) -> Any? {
        visit(castExpression.left)
        switch castExpression.kind {
        case .As: state.write(" as ")
        case .OptionalAs: state.write(" as? ")
        case .AsExclamation: state.write(" as! ")
        case .AsBitCast: state.write(" as!! ")
        case .Is: state.write(" is ")
        }
        visit(castExpression.right)
        return nil
    }

    @discardableResult
    public override func visitTry(
        _ tryExpression: AST.Try, additional: Any? = nil
    ) -> Any? {
        switch tryExpression.kind {
        case .Try: state.write("try ")
        case .OptionalTry: state.write("try? ")
        case .TryExclamation: state.write("try! ")
        }
        visit(tryExpression.expression)
        return nil
    }

    @discardableResult
    public override func visitAwait(
        _ awaitExpression: AST.Await, additional: Any? = nil
    ) -> Any? {
        state.write("await ")
        visit(awaitExpression.expression)
        return nil
    }

    @discardableResult
    public override func visitSubscript(_ subscriptExpr: AST.Subscript, additional: Any? = nil)
        -> Any?
    {
        writePostfixBase(subscriptExpr.base)
        state.write("[")
        for (index, argument) in subscriptExpr.arguments.enumerated() {
            if index > 0 {
                state.write(", ")
            }
            if let label = argument.label {
                state.write(label.value + ": ")
            }
            visit(argument.value)
        }
        state.write("]")
        return nil
    }

    @discardableResult
    public override func visitForceUnwrap(
        _ forceUnwrap: AST.ForceUnwrap, additional: Any? = nil
    ) -> Any? {
        writePostfixBase(forceUnwrap.expression)
        writePostfixSeparator(forceUnwrap.expression)
        state.write("!")
        return nil
    }

    @discardableResult
    public override func visitOptionalBinding(
        _ optionalBinding: AST.OptionalBinding, additional: Any? = nil
    ) -> Any? {
        state.write(optionalBinding.token.value + " " + optionalBinding.name.value)
        if let typeExpression = optionalBinding.typeExpression {
            state.write(": ")
            visit(typeExpression)
        }
        state.write(" = ")
        visit(optionalBinding.value)
        return nil
    }

    @discardableResult
    public override func visitCaseMatch(_ caseMatch: AST.CaseMatch, additional: Any? = nil) -> Any? {
        state.write("case ")
        visit(caseMatch.pattern)
        state.write(" = ")
        visit(caseMatch.subject)
        return nil
    }

    @discardableResult
    public override func visitBindingPattern(
        _ bindingPattern: AST.BindingPattern, additional: Any? = nil
    ) -> Any? {
        state.write(bindingPattern.token.value + " " + bindingPattern.name.value)
        if let typeExpression = bindingPattern.typeExpression {
            state.write(": ")
            visit(typeExpression)
        }
        if let subpattern = bindingPattern.subpattern {
            state.write(" @ ")
            visit(subpattern)
        }
        return nil
    }

    @discardableResult
    public override func visitWildcardPattern(
        _ wildcardPattern: AST.WildcardPattern, additional: Any? = nil
    ) -> Any? {
        state.write("_")
        return nil
    }

    @discardableResult
    public override func visitShorthandArgument(
        _ shorthandArgument: AST.ShorthandArgument, additional: Any? = nil
    ) -> Any? {
        state.write("$\(shorthandArgument.index)")
        return nil
    }

    @discardableResult
    public override func visitKeyPathExpression(
        _ keyPathExpression: AST.KeyPathExpression, additional: Any? = nil
    ) -> Any? {
        state.write("\\")
        if let root = keyPathExpression.root {
            visit(root)
        }
        if let rootPostfix = keyPathExpression.rootPostfix {
            state.write(rootPostfix.value)
        }
        for component in keyPathExpression.components {
            if let name = component.name {
                state.write(component.dotToken.value)
                state.write(name.value)
            }
            if !component.arguments.isEmpty {
                state.write("[")
                for (index, argument) in component.arguments.enumerated() {
                    if index > 0 {
                        state.write(", ")
                    }
                    if let label = argument.label {
                        state.write(label.value + ": ")
                    }
                    visit(argument.value)
                }
                state.write("]")
            }
            if let postfix = component.postfix {
                state.write(postfix.value)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitSizeofExpression(
        _ sizeofExpression: AST.SizeofExpression, additional: Any? = nil
    ) -> Any? {
        state.write("sizeof(")
        visit(sizeofExpression.type)
        state.write(")")
        return nil
    }

    @discardableResult
    public override func visitStringInterpolation(
        _ interpolation: AST.StringInterpolation, additional: Any? = nil
    ) -> Any? {
        let isRaw = interpolation.segments.contains {
            if case let .Literal(token) = $0 {
                return token.isRaw
            }
            return false
        }
        state.write(isRaw ? "#\"" : "\"")
        for segment in interpolation.segments {
            switch segment {
            case let .Literal(token):
                if isRaw {
                    state.write(token.value)
                } else {
                    state.write(encodeString(token.value))
                }
            case let .Expression(expression):
                state.write(isRaw ? "\\#(" : "\\(")
                visit(expression)
                state.write(")")
            }
        }
        state.write(isRaw ? "\"#" : "\"")
        return nil
    }

    private func printContracts(_ contracts: [AST.Contract]) {
        for contract in contracts {
            state.write(" " + contract.keyword.value + " ")
            visit(contract.expression)
        }
    }

    private func printDecreases(_ decreases: [AST.Expression]?) {
        guard let decreases else {
            return
        }
        state.write(" decreases ")
        for (i, expr) in decreases.enumerated() {
            if i > 0 {
                state.write(", ")
            }
            visit(expr)
        }
    }

    private func printTacticBlock(_ proofBody: AST.TacticBlock?) {
        guard let proofBody else {
            return
        }
        state.write(" by {")
        for (i, tactic) in proofBody.tactics.enumerated() {
            if i > 0 {
                state.write("; ")
            }
            state.write(tactic.name.value)
            for arg in tactic.arguments {
                state.write(" ")
                visit(arg)
            }
        }
        state.write(" }")
    }

    @discardableResult
    public override func visitTheoremDecl(
        _ theoremDecl: AST.TheoremDecl, additional: Any? = nil
    ) -> Any? {
        let attributes = attributesText(theoremDecl.attributes)
        let modifiers = modifiersText(theoremDecl.modifiers)
        if !attributes.isEmpty {
            state.write(attributes)
            state.write("\n")
            state.write(state.indentPrefix())
            if !modifiers.isEmpty {
                state.write(modifiers + " ")
            }
        } else if !modifiers.isEmpty {
            state.write(modifiers + " ")
        }
        state.write(theoremDecl.keyword.value + " " + theoremDecl.name.value)
        if let genericDecl = theoremDecl.genericDecl {
            state.write(genericDeclText(genericDecl))
        }
        state.write(
            parametersText(theoremDecl.parameters, vararg: false)
        )
        state.write(" : ")
        visit(theoremDecl.propExpression)
        printTacticBlock(theoremDecl.proofBody)
        return nil
    }

    @discardableResult
    public override func visitQuantifierExpr(
        _ quantifierExpr: AST.QuantifierExpr, additional: Any? = nil
    ) -> Any? {
        state.write(quantifierExpr.keyword.value)
        state.write(
            parametersText(quantifierExpr.parameters, vararg: false)
        )
        state.write(", ")
        visit(quantifierExpr.body)
        return nil
    }

    @discardableResult
    public override func visitImplyExpr(
        _ implyExpr: AST.ImplyExpr, additional: Any? = nil
    ) -> Any? {
        visit(implyExpr.lhs)
        state.write(" => ")
        visit(implyExpr.rhs)
        return nil
    }

    @discardableResult
    public override func visitPropConjunction(
        _ propConjunction: AST.PropConjunction, additional: Any? = nil
    ) -> Any? {
        visit(propConjunction.lhs)
        state.write(" && ")
        visit(propConjunction.rhs)
        return nil
    }

    @discardableResult
    public override func visitPropDisjunction(
        _ propDisjunction: AST.PropDisjunction, additional: Any? = nil
    ) -> Any? {
        visit(propDisjunction.lhs)
        state.write(" || ")
        visit(propDisjunction.rhs)
        return nil
    }

    @discardableResult
    public override func visitPropNegation(
        _ propNegation: AST.PropNegation, additional: Any? = nil
    ) -> Any? {
        state.write("!")
        visit(propNegation.operand)
        return nil
    }

    @discardableResult
    public override func visitPropEquality(
        _ propEquality: AST.PropEquality, additional: Any? = nil
    ) -> Any? {
        visit(propEquality.lhs)
        state.write(" " + propEquality.op.value + " ")
        visit(propEquality.rhs)
        return nil
    }
}
