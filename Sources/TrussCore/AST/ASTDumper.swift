extension AST.ModifierKind {
    var sourceText: String {
        switch self {
        case let .Open(setter): setter ? "open(set)" : "open"
        case let .Public(setter): setter ? "public(set)" : "public"
        case let .Protected(setter): setter ? "protected(set)" : "protected"
        case let .PackagePrivate(setter): setter ? "packageprivate(set)" : "packageprivate"
        case let .Internal(setter): setter ? "internal(set)" : "internal"
        case let .FilePrivate(setter): setter ? "fileprivate(set)" : "fileprivate"
        case let .Private(setter): setter ? "private(set)" : "private"
        case .Abstract: "abstract"
        case .Final: "final"
        case .Mutating: "mutating"
        case .Nonmutating: "nonmutating"
        case .Convenience: "convenience"
        case .Override: "override"
        case .Static: "static"
        case .Lazy: "lazy"
        case .Weak: "weak"
        case .Unowned: "unowned"
        case .Indirect: "indirect"
        case .Isolated: "isolated"
        }
    }
}

public extension AST {
    final class Dumper: Visitor {
        private final class Writer {
            var lines: [String] = []
            private var prefixes: [String] = []
            private var connector = ""

            func node(_ text: String) {
                lines.append(prefixes.dropLast().joined() + connector + text)
            }

            func branch(_ isLast: Bool, _ body: () -> Void) {
                prefixes.append(isLast ? "  " : "| ")
                let saved = connector
                connector = isLast ? "`-" : "|-"
                body()
                connector = saved
                prefixes.removeLast()
            }
        }

        private let writer = Writer()

        public func dump(_ node: AstNode) -> String {
            visit(node)
            return writer.lines.joined(separator: "\n")
        }

        private func dumpNode(_ text: String, children: [() -> Void] = []) {
            writer.node(text)
            for (index, child) in children.enumerated() {
                writer.branch(index == children.count - 1, child)
            }
        }

        private func modifiersText(_ modifiers: [Modifier]) -> String {
            if modifiers.isEmpty {
                return ""
            }
            return " [" + modifiers.map(\.kind.sourceText).joined(separator: ", ") + "]"
        }

        private func attributesText(_ attributes: [Attribute]) -> String {
            if attributes.isEmpty {
                return ""
            }
            return " "
                + attributes.map { attribute in
                    var parts: [String] = []
                    if !attribute.arguments.isEmpty {
                        parts.append(
                            "("
                                + attribute.arguments.map { $0.map(\.value).joined(separator: " ") }
                                .joined(separator: ", ") + ")"
                        )
                    }
                    if !attribute.labeledArguments.isEmpty {
                        let sorted = attribute.labeledArguments.sorted {
                            $0.key.pos.pos < $1.key.pos.pos
                        }
                        let labeled = sorted.map {
                            "\($0.key.value): \($0.value.map(\.value).joined(separator: " "))"
                        }.joined(separator: ", ")
                        parts.append("(" + labeled + ")")
                    }
                    return "#[" + attribute.name.value + parts.joined() + "]"
                }.joined(separator: " ")
        }

        private func tyText(_ ty: TrussType.TrussType?) -> String {
            guard let ty else {
                return ""
            }
            return " ty:" + typeText(ty)
        }

        private func flagsText(_ expression: Expression) -> String {
            var text = ""
            if expression.isLeftValue {
                text += " lvalue"
            }
            if expression.willBeCalled {
                text += " willBeCalled"
            }
            return text
        }

        private func staticIsText(_ result: Cast.StaticIsResult?) -> String {
            switch result {
            case .StaticTrue: " isStatic=true"
            case .StaticFalse: " isStatic=false"
            case nil: ""
            }
        }

        private func staticAsText(_ result: Cast.StaticAsResult?) -> String {
            switch result {
            case .Upcast: " asStatic=upcast"
            case .Numeric: " asStatic=numeric"
            case nil: ""
            }
        }

        private func typeText(_ ty: TrussType.TrussType) -> String {
            switch ty {
            case is TrussType.VoidType: return "VoidType"
            case is TrussType.NeverType: return "NeverType"
            case is TrussType.ErrorType: return "ErrorType"
            case let nominal as TrussType.NominalType:
                return "\(nominalKind(nominal))(\(nominal.name))#\(nominal.id.id)"
            case let builtin as TrussType.BuiltinType:
                return "Builtin.\(builtin.name)"
            case let optional as TrussType.GenericInstantiation
                where optional.base.name == "Optional":
                if let wrapped = optional.arguments.first {
                    return "Optional(\(typeText(wrapped)))"
                }
                return "Optional(?)"
            case let pointer as TrussType.PointerType:
                return "Pointer(\(typeText(pointer.pointee))\(pointer.isNonnull ? "!" : ""))"
            case let tuple as TrussType.TupleType:
                return "Tuple([" + tuple.elements.map { element in
                    if let label = element.label {
                        return "\(label):\(typeText(element.type))"
                    }
                    return typeText(element.type)
                }.joined(separator: ", ") + "])"
            case let function as TrussType.FunctionType:
                return functionLikeText(
                    parameters: function.parameters.map { (label: $0.label, type: $0.type) },
                    selfType: function.selfType, isFunction: true,
                    isVariadic: function.isVariadic,
                    isAsync: function.isAsync, isThrowing: function.isThrowing,
                    throwsTypes: function.throwsTypes, returnType: function.returnType
                )
            case let closure as TrussType.ClosureType:
                return functionLikeText(
                    parameters: closure.parameters.map { (label: $0.label, type: $0.type) },
                    selfType: closure.selfType, isFunction: false,
                    isVariadic: closure.isVariadic,
                    isAsync: closure.isAsync, isThrowing: closure.isThrowing,
                    throwsTypes: closure.throwsTypes, returnType: closure.returnType
                )
            case let composition as TrussType.CompositionType:
                return "Composition("
                    + composition.members.map(typeText).joined(separator: " & ") + ")"
            case let variadic as TrussType.VariadicType:
                return "Variadic(\(typeText(variadic.base)))"
            case let generic as TrussType.GenericInstantiation:
                return "Generic(\(typeText(generic.base))<"
                    + generic.arguments.map(typeText).joined(separator: ", ") + ">)"
            case let variable as TrussType.TypeVariableType:
                let name = variable.name ?? "\(variable.id.id)"
                if let binding = variable.binding {
                    return "Var(\(name))->\(typeText(binding))"
                }
                return "Var(\(name))"
            case let forall as TrussType.ForallType:
                return "forall "
                    + forall.parameters.map(\.name).joined(separator: ", ") + ". "
                    + typeText(forall.body)
            case let genericParam as TrussType.GenericParamType:
                return "GenericParam(\(genericParam.name))"
            default: return "?"
            }
        }

        private func functionLikeText(
            parameters: [(label: String?, type: TrussType.TrussType)],
            selfType: TrussType.TrussType?, isFunction: Bool, isVariadic: Bool,
            isAsync: Bool, isThrowing: Bool, throwsTypes: [TrussType.TrussType],
            returnType: TrussType.TrussType
        ) -> String {
            let selfText = selfType.map { typeText($0) + "." } ?? ""
            var text = selfText + (isFunction ? "func(" : "(")
            text += parameters.enumerated().map { index, parameter in
                var type = typeText(parameter.type)
                if isVariadic, index == parameters.count - 1 {
                    type += "..."
                }
                if let label = parameter.label {
                    return "\(label): \(type)"
                }
                return type
            }.joined(separator: ", ")
            text += ")"
            if isAsync {
                text += " async"
            }
            if isThrowing {
                text += " throws"
                if !throwsTypes.isEmpty {
                    text += "(" + throwsTypes.map(typeText).joined(separator: ", ") + ")"
                }
            }
            text += " -> " + typeText(returnType)
            return text
        }

        private func nominalKind(_ type: TrussType.NominalType) -> String {
            switch type {
            case is TrussType.StructType: "StructType"
            case is TrussType.ClassType: "ClassType"
            case is TrussType.EnumType: "EnumType"
            case is TrussType.ProtocolType: "ProtocolType"
            case is TrussType.ActorType: "ActorType"
            default: "NominalType"
            }
        }

        private func symText(_ symbol: Symbol.Symbol?) -> String {
            guard let symbol else {
                return ""
            }
            return " sym:\(symbol.name)#\(symbol.id.id)"
        }

        private func superclassText(_ superclass: Symbol.ClassSymbol?) -> String {
            guard let superclass else {
                return ""
            }
            return " super:\(superclass.name)#\(superclass.id.id)"
        }

        private func overloadsText(_ overloads: [Symbol.FunctionSymbol]?) -> String {
            guard let overloads, !overloads.isEmpty else {
                return ""
            }
            let rendered = overloads.map(signatureText).joined(separator: ", ")
            return " overloads:\(overloads.count) [\(rendered)]"
        }

        private func signatureText(_ symbol: Symbol.FunctionSymbol) -> String {
            var text = symbol.name + "("
            let labels = symbol.signature.labels
            let hasDefaults = symbol.signature.hasDefaults
            let isVararg = symbol.signature.isVararg
            for (index, label) in labels.enumerated() {
                if index > 0 {
                    text += ", "
                }
                if let label {
                    text += label
                } else {
                    text += "_"
                }
                text += ":"
                if index < hasDefaults.count, hasDefaults[index] {
                    text += " ="
                }
                if index < isVararg.count, isVararg[index] {
                    text += " ..."
                }
            }
            text += ")"
            return text
        }

        private func escapeString(_ value: String) -> String {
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

        private func throwsText(_ throwsClause: ThrowsClause?) -> String {
            guard let throwsClause else {
                return ""
            }
            if throwsClause.types == nil {
                return " throws"
            }
            return " throws(\(throwsClause.types!.count) types)"
        }

        private func declText(_ name: String, _ decl: Decl) -> String {
            name + modifiersText(decl.modifiers) + attributesText(decl.attributes)
        }

        private func parameterNodes(_ parameters: [FunctionDecl.Parameter]) -> [() -> Void] {
            parameters.map { parameter in
                {
                    var text = "Parameter \(parameter.name.value)"
                    if let label = parameter.label {
                        text += " label:\(label.value)"
                    }
                    var children: [() -> Void] = []
                    if let type = parameter.typeExpression {
                        children.append { self.visit(type) }
                    }
                    if let defaultValue = parameter.defaultValue {
                        children.append {
                            self.dumpNode("Default", children: [{ self.visit(defaultValue) }])
                        }
                    }
                    self.dumpNode(text, children: children)
                }
            }
        }

        private func whereRequirementNode(_ requirement: WhereRequirement) {
            var children: [() -> Void] = [{ self.visit(requirement.left) }]
            switch requirement.constraint {
            case let .Conformance(expression):
                children.append {
                    self.dumpNode("Conformance", children: [{ self.visit(expression) }])
                }
            case let .Equality(expression):
                children.append {
                    self.dumpNode("Equality", children: [{ self.visit(expression) }])
                }
            }
            dumpNode("WhereRequirement", children: children)
        }

        private func whereClauseNodes(_ requirements: [WhereRequirement]) -> [() -> Void] {
            requirements.map { requirement in
                { self.whereRequirementNode(requirement) }
            }
        }

        private func throwsClauseNodes(_ throwsClause: ThrowsClause?) -> [() -> Void] {
            guard let throwsClause, let types = throwsClause.types else {
                return []
            }
            return types.map { type in
                { self.dumpNode("Throws", children: [{ self.visit(type) }]) }
            }
        }

        private func statementNodes(_ statements: [Statement]) -> [() -> Void] {
            statements.map { statement in
                { self.visit(statement) }
            }
        }

        @discardableResult
        public override func visitProgram(_ program: Program, additional: Any? = nil) -> Any? {
            dumpNode(
                "Program \"\(program.packageName)\"", children: statementNodes(program.statements)
            )
            return nil
        }

        @discardableResult
        public override func visitGenericDecl(
            _ genericDecl: GenericDecl, additional: Any? = nil
        )
            -> Any?
        {
            dumpNode(
                "GenericDecl",
                children: genericDecl.generics.map { generic in
                    { self.visitGenericParameter(generic, additional: additional) }
                }
            )
            return nil
        }

        @discardableResult
        public override func visitGenericParameter(
            _ genericParameter: GenericParameter, additional: Any? = nil
        ) -> Any? {
            var text = "GenericParameter "
            if genericParameter.eachToken != nil {
                text += "each "
            }
            text += genericParameter.name.value
            var children: [() -> Void] = []
            if let constraint = genericParameter.constraint {
                children.append { self.visit(constraint) }
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitEmptyStatement(
            _ emptyStatement: EmptyStatement, additional: Any? = nil
        ) -> Any? {
            dumpNode("EmptyStatement")
            return nil
        }

        @discardableResult
        public override func visitErrorExpressionStatement(
            _ errorStatement: ErrorExpressionStatement, additional: Any? = nil
        ) -> Any? {
            dumpNode("ErrorExpressionStatement")
            return nil
        }

        @discardableResult
        public override func visitImport(_ importStatement: Import, additional: Any? = nil)
            -> Any?
        {
            dumpNode("Import " + renderImportNode(importStatement.node))
            return nil
        }

        public override func visitOperatorImport(
            _ operatorImport: OperatorImport, additional: Any? = nil
        ) -> Any? {
            dumpNode("OperatorImport " + renderImportNode(operatorImport.node))
            return nil
        }

        private func renderImportNode(_ node: ImportNode) -> String {
            switch node {
            case let .Name(token), let .Self_(token): token.value
            case let .Alias(token, alias): token.value + " as " + alias.value
            case let .Member(token, sub): token.value + "." + renderImportNode(sub)
            case .Wildcard: "*"
            case let .List(items):
                "{" + items.map { renderImportNode($0) }.joined(separator: ", ") + "}"
            }
        }

        @discardableResult
        public override func visitExternDecl(_ externDecl: ExternDecl, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = []
            switch externDecl.body {
            case let .Block(statements):
                children.append(contentsOf: statementNodes(statements))
            case let .Declaration(decl):
                children.append { self.visit(decl) }
            }
            dumpNode(
                declText("ExternDecl \(externDecl.convention.value)", externDecl),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitExpressionStatement(
            _ expressionStatement: ExpressionStatement, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ExpressionStatement", children: [{ self.visit(expressionStatement.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitTypeAliasDecl(
            _ typeAliasDecl: TypeAliasDecl, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                declText("TypeAliasDecl \(typeAliasDecl.name.value)", typeAliasDecl)
                    + symText(typeAliasDecl.symbol),
                children: [{ self.visit(typeAliasDecl.typeExpression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitModuleDecl(_ moduleDecl: ModuleDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("ModuleDecl \(moduleDecl.name.value)", moduleDecl)
                    + symText(moduleDecl.symbol),
                children: statementNodes(moduleDecl.body)
            )
            return nil
        }

        @discardableResult
        public override func visitOperatorDecl(
            _ operatorDecl: OperatorDecl, additional: Any? = nil
        ) -> Any? {
            let kindText =
                switch operatorDecl.kind {
                case let .Infix(token): "infix \(token.value)"
                case let .Prefix(token): "prefix \(token.value)"
                case let .Postfix(token): "postfix \(token.value)"
                }
            let text = declText("OperatorDecl \(kindText)", operatorDecl)
            if let group = operatorDecl.group {
                dumpNode(text, children: [{ self.visit(group) }])
            } else {
                dumpNode(text)
            }
            return nil
        }

        @discardableResult
        public override func visitPrecedenceGroupDecl(
            _ precedenceGroupDecl: PrecedenceGroupDecl, additional: Any? = nil
        ) -> Any? {
            var text = declText(
                "PrecedenceGroupDecl \(precedenceGroupDecl.name.value)", precedenceGroupDecl
            )
            switch precedenceGroupDecl.associativity {
            case .Left: text += " [left]"
            case .Right: text += " [right]"
            case .None: break
            }
            if precedenceGroupDecl.assignment {
                text += " [assignment]"
            }
            var children: [() -> Void] = []
            if !precedenceGroupDecl.higherThan.isEmpty {
                children.append {
                    self.dumpNode(
                        "HigherThan",
                        children: precedenceGroupDecl.higherThan.map { expression in
                            { self.visit(expression) }
                        }
                    )
                }
            }
            if !precedenceGroupDecl.lowerThan.isEmpty {
                children.append {
                    self.dumpNode(
                        "LowerThan",
                        children: precedenceGroupDecl.lowerThan.map { expression in
                            { self.visit(expression) }
                        }
                    )
                }
            }
            dumpNode(text, children: children)
            return nil
        }

        private func typeDeclNodes(
            _ genericDecl: GenericDecl?, _ conformances: [Expression],
            _ whereClause: [WhereRequirement]?, _ body: [Statement]
        ) -> [() -> Void] {
            var children: [() -> Void] = []
            if let genericDecl {
                children.append { self.visitGenericDecl(genericDecl) }
            }
            for conformance in conformances {
                children.append {
                    self.dumpNode("Conformance", children: [{ self.visit(conformance) }])
                }
            }
            if let whereClause {
                children.append(contentsOf: whereClauseNodes(whereClause))
            }
            children.append(contentsOf: statementNodes(body))
            return children
        }

        @discardableResult
        public override func visitStructDecl(_ structDecl: StructDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("StructDecl \(structDecl.name.value)", structDecl)
                    + symText(structDecl.symbol),
                children: typeDeclNodes(
                    structDecl.genericDecl, structDecl.conformances, structDecl.whereClause,
                    structDecl.body
                )
            )
            return nil
        }

        @discardableResult
        public override func visitClassDecl(_ classDecl: ClassDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("ClassDecl \(classDecl.name.value)", classDecl)
                    + symText(classDecl.symbol)
                    + superclassText((classDecl.symbol as? Symbol.ClassSymbol)?.superclass),
                children: typeDeclNodes(
                    classDecl.genericDecl, classDecl.inheritanceClauses, classDecl.whereClause,
                    classDecl.body
                )
            )
            return nil
        }

        @discardableResult
        public override func visitActorDecl(_ actorDecl: ActorDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("ActorDecl \(actorDecl.name.value)", actorDecl)
                    + symText(actorDecl.symbol),
                children: typeDeclNodes(
                    actorDecl.genericDecl, actorDecl.conformances, actorDecl.whereClause,
                    actorDecl.body
                )
            )
            return nil
        }

        @discardableResult
        public override func visitProtocolDecl(
            _ protocolDecl: ProtocolDecl, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                declText("ProtocolDecl \(protocolDecl.name.value)", protocolDecl)
                    + symText(protocolDecl.symbol),
                children: typeDeclNodes(
                    protocolDecl.genericDecl, protocolDecl.conformances, protocolDecl.whereClause,
                    protocolDecl.body
                )
            )
            return nil
        }

        @discardableResult
        public override func visitExtensionDecl(
            _ extensionDecl: ExtensionDecl, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = [{ self.visit(extensionDecl.base) }]
            for conformance in extensionDecl.conformances {
                children.append {
                    self.dumpNode("Conformance", children: [{ self.visit(conformance) }])
                }
            }
            children.append(contentsOf: statementNodes(extensionDecl.body))
            dumpNode(declText("ExtensionDecl", extensionDecl), children: children)
            return nil
        }

        @discardableResult
        public override func visitEnumDecl(_ enumDecl: EnumDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("EnumDecl \(enumDecl.name.value)", enumDecl)
                    + symText(enumDecl.symbol),
                children: typeDeclNodes(
                    enumDecl.genericDecl, enumDecl.conformances, enumDecl.whereClause, enumDecl.body
                )
            )
            return nil
        }

        @discardableResult
        public override func visitEnumCaseDecl(
            _ enumCaseDecl: EnumCaseDecl, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            for (index, element) in enumCaseDecl.elements.enumerated() {
                children.append {
                    var elementChildren: [() -> Void] = []
                    for associatedValue in element.associatedValues {
                        elementChildren.append {
                            var text = "AssociatedValue "
                            if let label = associatedValue.label {
                                text += "\(label.value):"
                            }
                            self.dumpNode(
                                text, children: [{ self.visit(associatedValue.typeExpression) }]
                            )
                        }
                    }
                    if let rawValue = element.rawValue {
                        elementChildren.append {
                            self.dumpNode("RawValue", children: [{ self.visit(rawValue) }])
                        }
                    }
                    var elementText = "Element \(element.name.value)"
                    if index < enumCaseDecl.symbols.count {
                        elementText += self.symText(enumCaseDecl.symbols[index])
                    }
                    self.dumpNode(elementText, children: elementChildren)
                }
            }
            dumpNode(declText("EnumCaseDecl", enumCaseDecl), children: children)
            return nil
        }

        @discardableResult
        public override func visitInitDecl(_ initDecl: InitDecl, additional: Any? = nil)
            -> Any?
        {
            var text = declText("InitDecl", initDecl) + symText(initDecl.symbol)
            if initDecl.optionalToken != nil {
                text += " ?"
            }
            if initDecl.asyncToken != nil {
                text += " async"
            }
            var children: [() -> Void] = []
            if let genericDecl = initDecl.genericDecl {
                children.append { self.visitGenericDecl(genericDecl) }
            }
            children.append(contentsOf: parameterNodes(initDecl.parameters))
            if let throwsClause = initDecl.throwsClause {
                text += throwsText(throwsClause)
                children.append(contentsOf: throwsClauseNodes(throwsClause))
            }
            children.append(contentsOf: statementNodes(initDecl.body ?? []))
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitDeinitDecl(_ deinitDecl: DeinitDecl, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                declText("DeinitDecl", deinitDecl) + symText(deinitDecl.symbol),
                children: statementNodes(deinitDecl.body)
            )
            return nil
        }

        @discardableResult
        public override func visitFunctionDecl(
            _ functionDecl: FunctionDecl, additional: Any? = nil
        ) -> Any? {
            var text = declText("FunctionDecl \(functionDecl.name.value)", functionDecl)
            if functionDecl.varargToken != nil {
                text += " [vararg]"
            }
            if functionDecl.asyncToken != nil {
                text += " async"
            }
            if let throwsClause = functionDecl.throwsClause {
                text += throwsText(throwsClause)
            }
            text += symText(functionDecl.symbol)
            var children: [() -> Void] = []
            if let genericDecl = functionDecl.genericDecl {
                children.append { self.visitGenericDecl(genericDecl) }
            }
            children.append(contentsOf: parameterNodes(functionDecl.parameters))
            if let throwsClause = functionDecl.throwsClause {
                children.append(contentsOf: throwsClauseNodes(throwsClause))
            }
            if let returnTypeExpression = functionDecl.returnTypeExpression {
                children.append { self.visit(returnTypeExpression) }
            }
            for contract in functionDecl.contracts {
                children.append {
                    self.dumpNode(
                        "\(contract.keyword.value)",
                        children: [{ self.visit(contract.expression) }]
                    )
                }
            }
            if let proofBody = functionDecl.proofBody {
                children.append {
                    self.dumpNode(
                        "ProofBody", children: proofBody.tactics.map { tactic in
                            { self.dumpNode("Tactic \(tactic.name.value)") }
                        }
                    )
                }
            }
            switch functionDecl.body {
            case let .Block(statements):
                children.append(contentsOf: statementNodes(statements))
            case let .Expression(expression):
                children.append {
                    self.dumpNode("BodyExpression", children: [{ self.visit(expression) }])
                }
            case nil:
                break
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitVariableDecl(
            _ variableDecl: VariableDecl, additional: Any? = nil
        ) -> Any? {
            var text = declText("VariableDecl \(variableDecl.name.value)", variableDecl)
            if variableDecl.asyncToken != nil {
                text += " async"
            }
            if variableDecl.internalToken != nil {
                text += " [internal]"
            }
            text += symText(variableDecl.symbol)
            var children: [() -> Void] = []
            if let typeExpression = variableDecl.typeExpression {
                children.append {
                    self.dumpNode("Type", children: [{ self.visit(typeExpression) }])
                }
            }
            if let initializer = variableDecl.initializer {
                children.append {
                    self.dumpNode("Initializer", children: [{ self.visit(initializer) }])
                }
            }
            for accessor in variableDecl.accessors {
                children.append { self.visitAccessor(accessor, additional: additional) }
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitReturn(_ ret: Return, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = []
            if let value = ret.value {
                children.append { self.visit(value) }
            }
            dumpNode("Return", children: children)
            return nil
        }

        @discardableResult
        public override func visitThrow(_ throwStatement: Throw, additional: Any? = nil)
            -> Any?
        {
            dumpNode("Throw", children: [{ self.visit(throwStatement.expression) }])
            return nil
        }

        @discardableResult
        public override func visitWhile(_ whileStatement: While, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = [{ self.visit(whileStatement.condition) }]
            for inv in whileStatement.invariants {
                children.append {
                    self.dumpNode(
                        "Invariant", children: [{ self.visit(inv.expression) }]
                    )
                }
            }
            if let decreases = whileStatement.decreases {
                children.append {
                    self.dumpNode(
                        "Decreases",
                        children: decreases.map { expr in { self.visit(expr) } }
                    )
                }
            }
            children.append(contentsOf: statementNodes(whileStatement.body))
            dumpNode("While", children: children)
            return nil
        }

        @discardableResult
        public override func visitLoop(_ loop: Loop, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = []
            children.append(contentsOf: statementNodes(loop.body))
            for inv in loop.invariants {
                children.append {
                    self.dumpNode(
                        "Invariant", children: [{ self.visit(inv.expression) }]
                    )
                }
            }
            if let decreases = loop.decreases {
                children.append {
                    self.dumpNode(
                        "Decreases",
                        children: decreases.map { expr in { self.visit(expr) } }
                    )
                }
            }
            dumpNode("Loop", children: children)
            return nil
        }

        @discardableResult
        public override func visitRepeatWhile(
            _ repeatWhile: RepeatWhile, additional: Any? = nil
        )
            -> Any?
        {
            var children: [() -> Void] = []
            children.append(contentsOf: statementNodes(repeatWhile.body))
            children.append { self.visit(repeatWhile.condition) }
            for inv in repeatWhile.invariants {
                children.append {
                    self.dumpNode(
                        "Invariant", children: [{ self.visit(inv.expression) }]
                    )
                }
            }
            if let decreases = repeatWhile.decreases {
                children.append {
                    self.dumpNode(
                        "Decreases",
                        children: decreases.map { expr in { self.visit(expr) } }
                    )
                }
            }
            dumpNode("RepeatWhile", children: children)
            return nil
        }

        @discardableResult
        public override func visitTheoremDecl(
            _ theoremDecl: TheoremDecl, additional: Any? = nil
        ) -> Any? {
            let text = declText(
                "\(theoremDecl.keyword.value) \(theoremDecl.name.value)", theoremDecl
            )
            var children: [() -> Void] = []
            for parameter in theoremDecl.parameters {
                children.append { self.dumpNode("Param \(parameter.name.value)") }
            }
            children.append {
                self.dumpNode(
                    "Prop", children: [{ self.visit(theoremDecl.propExpression) }]
                )
            }
            if let proofBody = theoremDecl.proofBody {
                children.append {
                    self.dumpNode(
                        "ProofBody", children: proofBody.tactics.map { tactic in
                            { self.dumpNode("Tactic \(tactic.name.value)") }
                        }
                    )
                }
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitQuantifierExpr(
            _ quantifierExpr: QuantifierExpr, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            for parameter in quantifierExpr.parameters {
                children.append { self.dumpNode("Param \(parameter.name.value)") }
            }
            children.append {
                self.dumpNode(
                    "Body", children: [{ self.visit(quantifierExpr.body) }]
                )
            }
            dumpNode(
                "Quantifier \(quantifierExpr.keyword.value)" + flagsText(quantifierExpr),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitImplyExpr(
            _ implyExpr: ImplyExpr, additional: Any? = nil
        ) -> Any? {
            let children: [() -> Void] = [
                { self.visit(implyExpr.lhs) },
                { self.visit(implyExpr.rhs) },
            ]
            dumpNode("Imply =>" + flagsText(implyExpr), children: children)
            return nil
        }

        @discardableResult
        public override func visitPropConjunction(
            _ propConjunction: PropConjunction, additional: Any? = nil
        ) -> Any? {
            let children: [() -> Void] = [
                { self.visit(propConjunction.lhs) },
                { self.visit(propConjunction.rhs) },
            ]
            dumpNode("PropConjunction &&" + flagsText(propConjunction), children: children)
            return nil
        }

        @discardableResult
        public override func visitPropDisjunction(
            _ propDisjunction: PropDisjunction, additional: Any? = nil
        ) -> Any? {
            let children: [() -> Void] = [
                { self.visit(propDisjunction.lhs) },
                { self.visit(propDisjunction.rhs) },
            ]
            dumpNode("PropDisjunction ||" + flagsText(propDisjunction), children: children)
            return nil
        }

        @discardableResult
        public override func visitPropNegation(
            _ propNegation: PropNegation, additional: Any? = nil
        ) -> Any? {
            let children: [() -> Void] = [
                { self.visit(propNegation.operand) },
            ]
            dumpNode("PropNegation !" + flagsText(propNegation), children: children)
            return nil
        }

        @discardableResult
        public override func visitPropEquality(
            _ propEquality: PropEquality, additional: Any? = nil
        ) -> Any? {
            let children: [() -> Void] = [
                { self.visit(propEquality.lhs) },
                { self.visit(propEquality.rhs) },
            ]
            dumpNode(
                "PropEquality \(propEquality.op.value)" + flagsText(propEquality),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitGuard(_ guardStatement: Guard, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = [{ self.visit(guardStatement.condition) }]
            children.append(contentsOf: statementNodes(guardStatement.body))
            dumpNode("Guard", children: children)
            return nil
        }

        @discardableResult
        public override func visitFor(_ forStatement: For, additional: Any? = nil) -> Any? {
            var text = "For"
            if forStatement.asyncToken != nil {
                text += " async"
            }
            if forStatement.caseToken != nil {
                text += " case"
            }
            var children: [() -> Void] = [
                { self.dumpNode("Pattern", children: [{ self.visit(forStatement.pattern) }]) },
                { self.dumpNode("Sequence", children: [{ self.visit(forStatement.sequence) }]) },
            ]
            if let whereClause = forStatement.whereClause {
                children.append {
                    self.dumpNode("Where", children: [{ self.visit(whereClause) }])
                }
            }
            children.append(contentsOf: statementNodes(forStatement.body))
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitDefer(_ deferStatement: Defer, additional: Any? = nil)
            -> Any?
        {
            dumpNode("Defer", children: statementNodes(deferStatement.body))
            return nil
        }

        @discardableResult
        public override func visitAsm(_ asmStatement: Asm, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = []
            for template in asmStatement.templates {
                children.append { self.visit(template) }
            }
            for binding in asmStatement.bindings {
                children.append {
                    var text =
                        "Binding \(binding.name.value) = \(binding.kind.value)(\(binding.constraint.value))"
                    if let local = binding.local {
                        text += " \(local.value)"
                    }
                    self.dumpNode(text)
                }
            }
            if !asmStatement.options.isEmpty {
                children.append {
                    self.dumpNode(
                        "Options \(asmStatement.options.map(\.value).joined(separator: ", "))"
                    )
                }
            }
            dumpNode("Asm", children: children)
            return nil
        }

        @discardableResult
        public override func visitBreak(_ breakStatement: Break, additional: Any? = nil)
            -> Any?
        {
            var text = "Break"
            if let label = breakStatement.label {
                text += " \(label.value)"
            }
            dumpNode(text)
            return nil
        }

        @discardableResult
        public override func visitContinue(
            _ continueStatement: Continue, additional: Any? = nil
        )
            -> Any?
        {
            var text = "Continue"
            if let label = continueStatement.label {
                text += " \(label.value)"
            }
            dumpNode(text)
            return nil
        }

        @discardableResult
        public override func visitGoto(_ gotoStatement: Goto, additional: Any? = nil) -> Any? {
            dumpNode("Goto \(gotoStatement.label.value)")
            return nil
        }

        @discardableResult
        public override func visitLabeledStatement(
            _ labeledStatement: LabeledStatement, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "LabeledStatement \(labeledStatement.label.value)",
                children: [{ self.visit(labeledStatement.body) }]
            )
            return nil
        }

        @discardableResult
        public override func visitAccessor(_ accessor: Accessor, additional: Any? = nil)
            -> Any?
        {
            var text =
                switch accessor.kind {
                case .Get: "Accessor get"
                case .Set: "Accessor set"
                case .WillSet: "Accessor willSet"
                case .DidSet: "Accessor didSet"
                }
            if let parameterName = accessor.parameterName {
                text += " \(parameterName.value)"
            }
            text += modifiersText(accessor.modifiers) + attributesText(accessor.attributes)
            var children: [() -> Void] = []
            switch accessor.body {
            case let .Block(statements):
                children.append(contentsOf: statementNodes(statements))
            case let .Expression(expression):
                children.append {
                    self.dumpNode("BodyExpression", children: [{ self.visit(expression) }])
                }
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitSubscriptDecl(
            _ subscriptDecl: SubscriptDecl, additional: Any? = nil
        ) -> Any? {
            var text = declText("SubscriptDecl", subscriptDecl) + symText(subscriptDecl.symbol)
            if subscriptDecl.asyncToken != nil {
                text += " async"
            }
            if let throwsClause = subscriptDecl.throwsClause {
                text += throwsText(throwsClause)
            }
            var children: [() -> Void] = []
            if let genericDecl = subscriptDecl.genericDecl {
                children.append { self.visitGenericDecl(genericDecl) }
            }
            children.append(contentsOf: parameterNodes(subscriptDecl.parameters))
            if let throwsClause = subscriptDecl.throwsClause {
                children.append(contentsOf: throwsClauseNodes(throwsClause))
            }
            children.append {
                self.dumpNode("ReturnType", children: [{ self.visit(subscriptDecl.returnType) }])
            }
            for accessor in subscriptDecl.accessors {
                children.append { self.visitAccessor(accessor, additional: additional) }
            }
            dumpNode(text, children: children)
            return nil
        }

        @discardableResult
        public override func visitAssociatedTypeDecl(
            _ associatedTypeDecl: AssociatedTypeDecl, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            if let constraint = associatedTypeDecl.constraint {
                children.append {
                    self.dumpNode("Constraint", children: [{ self.visit(constraint) }])
                }
            }
            if let whereClause = associatedTypeDecl.whereClause {
                children.append(contentsOf: whereClauseNodes(whereClause))
            }
            dumpNode(
                declText("AssociatedTypeDecl \(associatedTypeDecl.name.value)", associatedTypeDecl)
                    + symText(associatedTypeDecl.symbol),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitErrorExpression(
            _ errorExpression: ErrorExpression, additional: Any? = nil
        ) -> Any? {
            dumpNode("ErrorExpression" + tyText(errorExpression.ty) + flagsText(errorExpression))
            return nil
        }

        @discardableResult
        public override func visitParenthetical(
            _ parentheticalExpression: Parenthetical, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ParentheticalExpression" + tyText(parentheticalExpression.ty)
                    + flagsText(parentheticalExpression),
                children: [{ self.visit(parentheticalExpression.inner) }]
            )
            return nil
        }

        @discardableResult
        public override func visitVariable(_ variable: Variable, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                "Variable \(variable.name.value)" + tyText(variable.ty) + symText(variable.symbol)
                    + overloadsText(variable.overloads) + flagsText(variable)
            )
            return nil
        }

        @discardableResult
        public override func visitGenericApplication(
            _ genericApplication: GenericApplication, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = [{ self.visit(genericApplication.base) }]
            for argument in genericApplication.genericArguments {
                children.append { self.dumpNode("Argument", children: [{ self.visit(argument) }]) }
            }
            dumpNode(
                "GenericApplication" + tyText(genericApplication.ty)
                    + flagsText(genericApplication), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitIntegerLiteral(
            _ integerLiteral: IntegerLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "IntegerLiteral \(integerLiteral.token.value)" + tyText(integerLiteral.ty)
                    + flagsText(integerLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitFloatLiteral(
            _ floatLiteral: FloatLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "FloatLiteral \(floatLiteral.token.value)" + tyText(floatLiteral.ty)
                    + flagsText(floatLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitStringLiteral(
            _ stringLiteral: StringLiteral, additional: Any? = nil
        ) -> Any? {
            let rawMarker = stringLiteral.token.isRaw ? " [raw]" : ""
            dumpNode(
                "StringLiteral \"\(escapeString(stringLiteral.token.value))\"" + rawMarker
                    + tyText(stringLiteral.ty) + flagsText(stringLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitCharLiteral(
            _ charLiteral: CharLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "CharLiteral \(charLiteral.token.value)" + tyText(charLiteral.ty)
                    + flagsText(charLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitBoolLiteral(
            _ boolLiteral: BoolLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "BoolLiteral \(boolLiteral.token.value)" + tyText(boolLiteral.ty)
                    + flagsText(boolLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitNullLiteral(
            _ nullLiteral: NullLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode("NullLiteral" + tyText(nullLiteral.ty) + flagsText(nullLiteral))
            return nil
        }

        @discardableResult
        public override func visitNullptrLiteral(
            _ nullPointerLiteral: NullptrLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "NullPointerLiteral" + tyText(nullPointerLiteral.ty) + flagsText(nullPointerLiteral)
            )
            return nil
        }

        @discardableResult
        public override func visitVoidLiteral(
            _ voidLiteral: VoidLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode("VoidLiteral" + tyText(voidLiteral.ty) + flagsText(voidLiteral))
            return nil
        }

        @discardableResult
        public override func visitIf(_ ifExpression: If, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = [
                { self.dumpNode("Condition", children: [{ self.visit(ifExpression.condition) }]) },
            ]
            children.append(contentsOf: statementNodes(ifExpression.then))
            if let elseKind = ifExpression.elseKind {
                switch elseKind {
                case let .Block(statements):
                    children.append {
                        self.dumpNode("Else", children: self.statementNodes(statements))
                    }
                case let .If(elseIfExpression):
                    children.append {
                        self.dumpNode("Else", children: [{ self.visitIf(elseIfExpression) }])
                    }
                }
            }
            dumpNode("If" + tyText(ifExpression.ty) + flagsText(ifExpression), children: children)
            return nil
        }

        @discardableResult
        public override func visitMatch(_ matchExpression: Match, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = [
                { self.dumpNode("Subject", children: [{ self.visit(matchExpression.subject) }]) },
            ]
            for matchCase in matchExpression.cases {
                children.append {
                    var caseChildren: [() -> Void] = []
                    for pattern in matchCase.patterns {
                        caseChildren.append {
                            self.dumpNode("Pattern", children: [{ self.visit(pattern) }])
                        }
                    }
                    if let whereCondition = matchCase.whereCondition {
                        caseChildren.append {
                            self.dumpNode("Where", children: [{ self.visit(whereCondition) }])
                        }
                    }
                    caseChildren.append(contentsOf: self.statementNodes(matchCase.body))
                    self.dumpNode("Case", children: caseChildren)
                }
            }
            dumpNode("Match" + tyText(matchExpression.ty) + flagsText(matchExpression), children: children)
            return nil
        }

        @discardableResult
        public override func visitDo(_ doExpression: Do, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = []
            children.append(contentsOf: statementNodes(doExpression.body))
            for catchClause in doExpression.catches {
                children.append {
                    var catchChildren: [() -> Void] = []
                    if let pattern = catchClause.pattern {
                        catchChildren.append {
                            self.dumpNode("Pattern", children: [{ self.visit(pattern) }])
                        }
                    }
                    if let whereCondition = catchClause.whereCondition {
                        catchChildren.append {
                            self.dumpNode("Where", children: [{ self.visit(whereCondition) }])
                        }
                    }
                    catchChildren.append(contentsOf: self.statementNodes(catchClause.body))
                    self.dumpNode("Catch", children: catchChildren)
                }
            }
            if let finallyBody = doExpression.finallyBody {
                children.append {
                    self.dumpNode("Finally", children: self.statementNodes(finallyBody))
                }
            }
            dumpNode("Do" + tyText(doExpression.ty) + flagsText(doExpression), children: children)
            return nil
        }

        @discardableResult
        public override func visitCall(_ call: Call, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = []
            if let inPlace = call.inPlace {
                children.append {
                    self.dumpNode("InPlace", children: [{ self.visit(inPlace) }])
                }
            }
            children.append { self.visit(call.callee) }
            for argument in call.arguments {
                children.append {
                    var text = "Argument"
                    if let label = argument.label {
                        text += " label:\(label.value)"
                    }
                    self.dumpNode(text, children: [{ self.visit(argument.value) }])
                }
            }
            for (label, closure) in call.trailingClosures {
                children.append {
                    var text = "TrailingClosure"
                    if let label {
                        text += " label:\(label.value)"
                    }
                    self.dumpNode(text, children: [{ self.visitClosure(closure) }])
                }
            }
            dumpNode("Call" + tyText(call.ty) + flagsText(call), children: children)
            return nil
        }

        @discardableResult
        public override func visitMemberAccess(
            _ memberAccess: MemberAccess, additional: Any? = nil
        ) -> Any? {
            var text = "MemberAccess \(memberAccess.member.value)"
            if memberAccess.isOptional {
                text += " ?"
            }
            dumpNode(
                text + tyText(memberAccess.ty) + symText(memberAccess.symbol)
                    + overloadsText(memberAccess.overloads) + flagsText(memberAccess),
                children: [{ self.visit(memberAccess.object) }]
            )
            return nil
        }

        @discardableResult
        public override func visitSelfType(
            _ selfTypeExpression: SelfType, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "SelfTypeExpression" + tyText(selfTypeExpression.ty) + flagsText(selfTypeExpression)
            )
            return nil
        }

        @discardableResult
        public override func visitSelfExpression(
            _ selfExpression: SelfExpression, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "SelfExpression" + tyText(selfExpression.ty) + symText(selfExpression.symbol)
                    + flagsText(selfExpression)
            )
            return nil
        }

        @discardableResult
        public override func visitSuperExpression(
            _ superExpression: SuperExpression, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "SuperExpression" + tyText(superExpression.ty) + symText(superExpression.symbol)
                    + flagsText(superExpression)
            )
            return nil
        }

        @discardableResult
        public override func visitImplicitMemberAccess(
            _ implicitMemberAccess: ImplicitMemberAccess, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ImplicitMemberAccess \(implicitMemberAccess.name.value)"
                    + tyText(implicitMemberAccess.ty) + symText(implicitMemberAccess.symbol)
                    + overloadsText(implicitMemberAccess.overloads) + flagsText(implicitMemberAccess)
            )
            return nil
        }

        @discardableResult
        public override func visitClosure(_ closure: Closure, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = []
            if let signature = closure.signature {
                children.append {
                    var text = "Signature"
                    if signature.asyncToken != nil {
                        text += " async"
                    }
                    if !signature.captureList.isEmpty {
                        text +=
                            " ["
                            + signature.captureList.map { item in
                                var itemText = SourcePrinter().print(item.expr)
                                if let specifier = item.specifier {
                                    itemText = specifier.value + " " + itemText
                                }
                                return itemText
                            }.joined(separator: ", ") + "]"
                    }
                    if let throwsClause = signature.throwsClause {
                        text += self.throwsText(throwsClause)
                    }
                    var signatureChildren: [() -> Void] = self.parameterNodes(signature.parameters)
                    if let throwsClause = signature.throwsClause {
                        signatureChildren.append(contentsOf: self.throwsClauseNodes(throwsClause))
                    }
                    if let returnType = signature.returnType {
                        signatureChildren.append { self.visit(returnType) }
                    }
                    self.dumpNode(text, children: signatureChildren)
                }
            }
            children.append(contentsOf: statementNodes(closure.body))
            dumpNode(
                "Closure" + tyText(closure.ty) + flagsText(closure), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitClosureType(
            _ closureType: ClosureType, additional: Any? = nil
        ) -> Any? {
            var text = "ClosureType"
            if closureType.asyncToken != nil {
                text += " async"
            }
            if let throwsClause = closureType.throwsClause {
                text += throwsText(throwsClause)
            }
            var children: [() -> Void] = []
            for parameter in closureType.parameters {
                var parameterText = "Parameter"
                if let label = parameter.label {
                    parameterText += " label:\(label.value)"
                }
                children.append {
                    self.dumpNode(parameterText, children: [{ self.visit(parameter.type) }])
                }
            }
            if let throwsClause = closureType.throwsClause {
                children.append(contentsOf: throwsClauseNodes(throwsClause))
            }
            children.append { self.visit(closureType.returnType) }
            dumpNode(
                text + tyText(closureType.ty) + flagsText(closureType), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitFunctionType(
            _ functionType: AST.FunctionType, additional: Any? = nil
        ) -> Any? {
            var text = "FunctionType"
            if functionType.asyncToken != nil {
                text += " async"
            }
            if let throwsClause = functionType.throwsClause {
                text += throwsText(throwsClause)
            }
            var children: [() -> Void] = []
            for parameter in functionType.parameters {
                var parameterText = "Parameter"
                if let label = parameter.label {
                    parameterText += " label:\(label.value)"
                }
                children.append {
                    self.dumpNode(parameterText, children: [{ self.visit(parameter.type) }])
                }
            }
            if let throwsClause = functionType.throwsClause {
                children.append(contentsOf: throwsClauseNodes(throwsClause))
            }
            children.append { self.visit(functionType.returnType) }
            dumpNode(
                text + tyText(functionType.ty) + flagsText(functionType), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitOptionalType(
            _ optionalType: OptionalType, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "OptionalType ?" + tyText(optionalType.ty) + flagsText(optionalType),
                children: [{ self.visit(optionalType.wrappedType) }]
            )
            return nil
        }

        @discardableResult
        public override func visitPointerType(
            _ pointerType: PointerType, additional: Any? = nil
        ) -> Any? {
            let suffix = pointerType.isNonnull ? "*!" : "*"
            dumpNode(
                "PointerType \(suffix)" + tyText(pointerType.ty) + flagsText(pointerType),
                children: [{ self.visit(pointerType.wrappedType) }]
            )
            return nil
        }

        @discardableResult
        public override func visitVariadicType(
            _ variadicType: VariadicType, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "VariadicType ..." + tyText(variadicType.ty) + flagsText(variadicType),
                children: [{ self.visit(variadicType.base) }]
            )
            return nil
        }

        @discardableResult
        public override func visitSomeType(_ someType: SomeType, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                "SomeType some" + tyText(someType.ty) + flagsText(someType),
                children: [{ self.visit(someType.wrappedType) }]
            )
            return nil
        }

        @discardableResult
        public override func visitAnyType(_ anyType: AnyType, additional: Any? = nil) -> Any? {
            dumpNode(
                "AnyType any" + tyText(anyType.ty) + flagsText(anyType),
                children: [{ self.visit(anyType.wrappedType) }]
            )
            return nil
        }

        @discardableResult
        public override func visitProtocolCompositionType(
            _ protocolCompositionType: ProtocolCompositionType, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ProtocolCompositionType &" + tyText(protocolCompositionType.ty)
                    + flagsText(protocolCompositionType),
                children: protocolCompositionType.types.map { type in
                    { self.visit(type) }
                }
            )
            return nil
        }

        @discardableResult
        public override func visitTuple(
            _ tuple: Tuple, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            for element in tuple.elements {
                children.append {
                    var text = "Element"
                    if let label = element.label {
                        text += " label:\(label.value)"
                    }
                    self.dumpNode(text, children: [{ self.visit(element.value) }])
                }
            }
            dumpNode(
                "TupleExpression" + tyText(tuple.ty) + flagsText(tuple), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitIsPattern(_ isPattern: IsPattern, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                "IsPattern is" + flagsText(isPattern),
                children: [{ self.visit(isPattern.typeExpression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitAsPattern(_ asPattern: AsPattern, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = [{ self.visit(asPattern.pattern) }]
            children.append { self.visit(asPattern.typeExpression) }
            dumpNode("AsPattern as" + flagsText(asPattern), children: children)
            return nil
        }

        @discardableResult
        public override func visitSequential(
            _ sequentialExpression: Sequential, additional: Any? = nil
        ) -> Any? {
            var text = "SequentialExpression "
            if sequentialExpression.ops.isEmpty {
                text += "(no ops)"
            } else {
                text += sequentialExpression.ops.map(\.value).joined(separator: " ")
            }
            dumpNode(
                text + tyText(sequentialExpression.ty) + flagsText(sequentialExpression),
                children: sequentialExpression.operands.map { operand in
                    { self.visit(operand) }
                }
            )
            return nil
        }

        @discardableResult
        public override func visitBinary(_ binary: Binary, additional: Any? = nil) -> Any? {
            var children: [() -> Void] = [{ self.visit(binary.left) }]
            children.append { self.visit(binary.right) }
            dumpNode(
                "Binary \(binary.operatorToken.value)" + tyText(binary.ty) + flagsText(binary),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitPrefix(_ prefixExpression: Prefix, additional: Any? = nil)
            -> Any?
        {
            dumpNode(
                "Prefix \(prefixExpression.operatorToken.value)" + tyText(prefixExpression.ty)
                    + flagsText(prefixExpression),
                children: [{ self.visit(prefixExpression.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitPostfix(
            _ postfixExpression: Postfix, additional: Any? = nil
        )
            -> Any?
        {
            dumpNode(
                "Postfix \(postfixExpression.operatorToken.value)" + tyText(postfixExpression.ty)
                    + flagsText(postfixExpression),
                children: [{ self.visit(postfixExpression.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitDereference(
            _ dereference: Dereference, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "Dereference *" + tyText(dereference.ty) + flagsText(dereference),
                children: [{ self.visit(dereference.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitAddressOf(
            _ addressOf: AddressOf, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "AddressOf &" + tyText(addressOf.ty) + flagsText(addressOf),
                children: [{ self.visit(addressOf.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitArrayLiteral(
            _ arrayLiteral: ArrayLiteral, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ArrayLiteral" + tyText(arrayLiteral.ty) + flagsText(arrayLiteral),
                children: arrayLiteral.elements.map { element in
                    { self.visit(element) }
                }
            )
            return nil
        }

        @discardableResult
        public override func visitDictionaryLiteral(
            _ dictionaryLiteral: DictionaryLiteral, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            for entry in dictionaryLiteral.entries {
                children.append {
                    let entryChildren: [() -> Void] = [
                        { self.dumpNode("Key", children: [{ self.visit(entry.key) }]) },
                        { self.dumpNode("Value", children: [{ self.visit(entry.value) }]) },
                    ]
                    self.dumpNode("Entry", children: entryChildren)
                }
            }
            dumpNode(
                "DictionaryLiteral" + tyText(dictionaryLiteral.ty) + flagsText(dictionaryLiteral),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitCast(
            _ castExpression: Cast, additional: Any? = nil
        ) -> Any? {
            let kindText =
                switch castExpression.kind {
                case .As: "as"
                case .OptionalAs: "as?"
                case .AsExclamation: "as!"
                case .AsBitCast: "as!!"
                case .Is: "is"
                }
            var children: [() -> Void] = [{ self.visit(castExpression.left) }]
            children.append { self.visit(castExpression.right) }
            let staticIsSuffix = staticIsText(castExpression.staticIsResult)
            let staticAsSuffix = staticAsText(castExpression.staticAsResult)
            dumpNode(
                "CastExpression \(kindText)" + tyText(castExpression.ty) + staticIsSuffix
                    + staticAsSuffix + flagsText(castExpression),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitTry(
            _ tryExpression: Try, additional: Any? = nil
        ) -> Any? {
            let kindText =
                switch tryExpression.kind {
                case .Try: "try"
                case .OptionalTry: "try?"
                case .TryExclamation: "try!"
                }
            dumpNode(
                "TryExpression \(kindText)" + tyText(tryExpression.ty) + flagsText(tryExpression),
                children: [{ self.visit(tryExpression.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitAwait(
            _ awaitExpression: Await, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "AwaitExpression await" + tyText(awaitExpression.ty) + flagsText(awaitExpression),
                children: [{ self.visit(awaitExpression.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitSubscript(
            _ subscriptExpr: Subscript, additional: Any? = nil
        )
            -> Any?
        {
            var children: [() -> Void] = [{ self.visit(subscriptExpr.base) }]
            for argument in subscriptExpr.arguments {
                children.append {
                    var text = "Argument"
                    if let label = argument.label {
                        text += " label:\(label.value)"
                    }
                    self.dumpNode(text, children: [{ self.visit(argument.value) }])
                }
            }
            dumpNode(
                "Subscript" + tyText(subscriptExpr.ty) + flagsText(subscriptExpr), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitForceUnwrap(
            _ forceUnwrap: ForceUnwrap, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ForceUnwrapExpression !" + tyText(forceUnwrap.ty) + flagsText(forceUnwrap),
                children: [{ self.visit(forceUnwrap.expression) }]
            )
            return nil
        }

        @discardableResult
        public override func visitOptionalBinding(
            _ optionalBinding: OptionalBinding, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            if let typeExpression = optionalBinding.typeExpression {
                children.append { self.visit(typeExpression) }
            }
            children.append { self.visit(optionalBinding.value) }
            dumpNode(
                "OptionalBinding \(optionalBinding.name.value)" + tyText(optionalBinding.ty)
                    + flagsText(optionalBinding),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitCaseMatch(_ caseMatch: CaseMatch, additional: Any? = nil)
            -> Any?
        {
            var children: [() -> Void] = [
                { self.dumpNode("Pattern", children: [{ self.visit(caseMatch.pattern) }]) },
            ]
            children.append { self.visit(caseMatch.subject) }
            dumpNode(
                "CaseMatch" + tyText(caseMatch.ty) + flagsText(caseMatch), children: children
            )
            return nil
        }

        @discardableResult
        public override func visitBindingPattern(
            _ bindingPattern: BindingPattern, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            if let typeExpression = bindingPattern.typeExpression {
                children.append { self.visit(typeExpression) }
            }
            if let subpattern = bindingPattern.subpattern {
                children.append { self.visit(subpattern) }
            }
            dumpNode(
                "BindingPattern \(bindingPattern.name.value)" + tyText(bindingPattern.ty)
                    + flagsText(bindingPattern),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitWildcardPattern(
            _ wildcardPattern: WildcardPattern, additional: Any? = nil
        ) -> Any? {
            dumpNode("WildcardPattern _" + tyText(wildcardPattern.ty) + flagsText(wildcardPattern))
            return nil
        }

        @discardableResult
        public override func visitShorthandArgument(
            _ shorthandArgument: ShorthandArgument, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "ShorthandArgument $\(shorthandArgument.index)" + tyText(shorthandArgument.ty)
                    + flagsText(shorthandArgument)
            )
            return nil
        }

        @discardableResult
        public override func visitKeyPathExpression(
            _ keyPathExpression: KeyPathExpression, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            if let root = keyPathExpression.root {
                children.append { self.dumpNode("Root", children: [{ self.visit(root) }]) }
            }
            if let rootPostfix = keyPathExpression.rootPostfix {
                children.append { self.dumpNode("RootPostfix \(rootPostfix.value)") }
            }
            for component in keyPathExpression.components {
                let nameText = component.name?.value ?? ""
                let argumentsText =
                    component.arguments.isEmpty ? "" : "[\(component.arguments.count)]"
                let postfixText = component.postfix?.value ?? ""
                let componentText =
                    if component.name != nil {
                        "\(component.dotToken.value)\(nameText)\(argumentsText)\(postfixText)"
                    } else {
                        "Subscript\(argumentsText)\(postfixText)"
                    }
                children.append {
                    self.dumpNode(
                        "Component \(componentText)"
                            + self.symText(component.symbol)
                            + self.overloadsText(component.overloads),
                        children: component.arguments.map { argument in
                            { self.visit(argument.value) }
                        }
                    )
                }
            }
            dumpNode(
                "KeyPathExpression" + tyText(keyPathExpression.ty) + flagsText(keyPathExpression),
                children: children
            )
            return nil
        }

        @discardableResult
        public override func visitSizeofExpression(
            _ sizeofExpression: SizeofExpression, additional: Any? = nil
        ) -> Any? {
            dumpNode(
                "SizeofExpression" + tyText(sizeofExpression.ty) + flagsText(sizeofExpression),
                children: [{ self.visit(sizeofExpression.type) }]
            )
            return nil
        }

        @discardableResult
        public override func visitStringInterpolation(
            _ interpolation: StringInterpolation, additional: Any? = nil
        ) -> Any? {
            var children: [() -> Void] = []
            for segment in interpolation.segments {
                switch segment {
                case let .Literal(token):
                    let rawMarker = token.isRaw ? " [raw]" : ""
                    children.append {
                        self.dumpNode("Literal \"\(self.escapeString(token.value))\"" + rawMarker)
                    }
                case let .Expression(expression):
                    children.append {
                        self.dumpNode("Interpolation", children: [{ self.visit(expression) }])
                    }
                }
            }
            dumpNode(
                "StringInterpolation" + tyText(interpolation.ty) + flagsText(interpolation),
                children: children
            )
            return nil
        }
    }
}
