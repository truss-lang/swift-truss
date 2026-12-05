import TrussCore

final class FunctionCollector {
    private let context: Context
    private let gen: GenerationContext

    init(context: Context, gen: GenerationContext) {
        self.context = context
        self.gen = gen
    }

    func collect(in program: AST.Program) {
        collectStatements(program.statements)
    }

    private func cname(_ attributes: [AST.Attribute]) -> String? {
        guard let attribute = attributes.first(where: { $0.name.value == "cname" }) else {
            return nil
        }
        guard attribute.arguments.count == 1 else {
            context.emitError(
                "cname attribute expects exactly one argument", at: attribute.name
            )
            return nil
        }
        return attribute.arguments.first?.first?.value ?? nil
    }

    private func collectStatements(_ statements: [AST.Statement]) {
        for statement in statements {
            switch statement {
            case let decl as AST.FunctionDecl:
                collectFunction(decl)
            case let decl as AST.InitDecl:
                collectInit(decl)
            case let decl as AST.DeinitDecl:
                collectDeinit(decl)
            case let decl as AST.SubscriptDecl:
                collectSubscript(decl)
            case let decl as AST.VariableDecl:
                collectVariable(decl)
                if let symbol = decl.symbol {
                    if symbol.kind == .Global || symbol.kind == .StaticProperty {
                        createGlobal(decl, symbol: symbol)
                    }
                }
            case let decl as AST.ModuleDecl:
                if let moduleSymbol = decl.symbol {
                    gen.modulePathStack.append(moduleSymbol)
                }
                collectStatements(decl.body)
                if decl.symbol != nil {
                    gen.modulePathStack.removeLast()
                }
            case let decl as AST.ExternDecl:
                gen.externContextStack.append(decl.convention.value)
                switch decl.body {
                case let .Block(statements):
                    collectStatements(statements)
                case let .Declaration(inner):
                    collectStatements([inner])
                }
                gen.externContextStack.removeLast()
            case let decl as AST.StructDecl:
                collectTypeStackPush(decl.symbol)
                collectStatements(decl.body)
                gen.collectTypeStack.removeLast()
            case let decl as AST.ClassDecl:
                registerClassModule(decl)
                registerDefaultInitializer(decl)
                registerSharedNoOpDeinitializer(decl)
                collectTypeStackPush(decl.symbol)
                collectStatements(decl.body)
                gen.collectTypeStack.removeLast()
            case let decl as AST.EnumDecl:
                collectTypeStackPush(decl.symbol)
                collectStatements(decl.body)
                gen.collectTypeStack.removeLast()
            case let decl as AST.ActorDecl:
                collectTypeStackPush(decl.symbol)
                collectStatements(decl.body)
                gen.collectTypeStack.removeLast()
            case let decl as AST.ProtocolDecl:
                collectStatements(decl.body)
            case let decl as AST.ExtensionDecl:
                collectStatements(decl.body)
            default:
                break
            }
        }
    }

    private func collectTypeStackPush(_ symbol: Symbol.NominalTypeSymbol?) {
        let resolved = symbol ?? Symbol.StructSymbol(id: Id.SymbolId(0), name: "")
        gen.collectTypeStack.append(resolved)
    }

    private func registerClassModule(_ decl: AST.ClassDecl) {
        guard let symbol = decl.symbol,
              let module = gen.currentModule
        else {
            return
        }
        gen.classModules[ObjectIdentifier(symbol)] = module
    }

    private func registerDefaultInitializer(_ decl: AST.ClassDecl) {
        guard let symbol = decl.symbol as? Symbol.ClassSymbol,
              symbol.initializers.isEmpty,
              symbol.superclass == nil,
              let typeId = symbol.typeId,
              let type = context.typeTable[typeId] as? TrussType.ClassType,
              let module = gen.currentModule
        else {
            return
        }
        let lowered = gen.typeLower.lower(type)
        let pointer = gen.registry.pointerType(pointee: lowered.id)
        let function = module.addFunction(
            name: gen.mangler.mangleDefaultInitializerName(type, modulePath: gen.modulePathStack),
            parameters: [TIR.Parameter(ty: pointer.id, name: "self")],
            returnType: pointer.id, isVariadic: false, isExtern: false, callingConvention: nil,
            parameterOwnership: [.Owned]
        )
        function.sourceRange = decl.sourceRange
        gen.defaultInitializers[ObjectIdentifier(symbol)] = function
    }

    private func registerSharedNoOpDeinitializer(_ decl: AST.ClassDecl) {
        guard let owner = decl.symbol, !chainHasDeinitializer(owner) else {
            return
        }
        guard let function = gen.sharedNoOpDeinitializer(sourceRange: decl.sourceRange) else {
            return
        }
        gen.sharedNoOpDeinitializerByClass[ObjectIdentifier(owner)] = function
    }

    private func chainHasDeinitializer(_ symbol: Symbol.NominalTypeSymbol) -> Bool {
        if symbol.deinitializer != nil {
            return true
        }
        guard let classSymbol = symbol as? Symbol.ClassSymbol else {
            return false
        }
        var superclass = classSymbol.superclass
        while let current = superclass {
            if current.deinitializer != nil {
                return true
            }
            superclass = current.superclass
        }
        return false
    }

    private func collectFunction(_ decl: AST.FunctionDecl) {
        guard let symbol = decl.symbol else {
            return
        }
        let functionType = symbol.functionType
        let returnType = functionType.map { gen.typeLower.lower($0.returnType) }
            ?? gen.registry.voidType()
        let inExternContext = !gen.externContextStack.isEmpty
        let name = cname(decl.attributes)
            ?? (inExternContext ? decl.name.value : gen.mangler.mangleFunctionName(
                symbol, baseName: decl.name.value,
                returnType: functionType?.returnType ?? TrussType.VoidType.INSTANCE,
                modulePath: gen.modulePathStack
            ))
        createFunction(
            symbol, name: name, returnType: returnType,
            parameters: decl.parameters, symbolType: symbol,
            isVariadic: decl.varargToken != nil,
            isExtern: inExternContext && decl.body == nil,
            callingConvention: inExternContext ? gen.externContextStack.last : nil
        )
    }

    private func collectInit(_ decl: AST.InitDecl) {
        guard decl.body != nil, let symbol = decl.symbol else {
            return
        }
        let initReturnType = symbol.functionType?.returnType ?? TrussType.VoidType.INSTANCE
        let name = cname(decl.attributes) ?? gen.mangler.mangleFunctionName(
            symbol, baseName: "init", returnType: initReturnType,
            modulePath: gen.modulePathStack
        )
        let ownerSymbol = symbol.memberOf.flatMap { context.id2Symbol[$0] } as? Symbol.NominalTypeSymbol
        let initReturnTypeLowered: TIRType.TIRType = if let ownerSymbol, let typeId = ownerSymbol.typeId,
                                                        let type = context.typeTable[typeId]
        {
            gen.registry.addressType(pointee: gen.typeLower.lower(type).id)
        } else {
            gen.registry.voidType()
        }
        createFunction(
            symbol, name: name, returnType: initReturnTypeLowered,
            parameters: decl.parameters, symbolType: symbol
        )
    }

    private func collectDeinit(_ decl: AST.DeinitDecl) {
        guard let owner = gen.collectTypeStack.last,
              let symbol = decl.symbol
        else {
            return
        }
        let name = cname(decl.attributes) ?? gen.mangler.mangleDeinitName(
            owner, modulePath: gen.modulePathStack
        )
        let function = createFunction(
            symbol, name: name, returnType: gen.registry.voidType(), symbolType: symbol
        )
        gen.deinitFunctions[ObjectIdentifier(decl)] = function
        gen.deinitOwners[ObjectIdentifier(decl)] = owner
    }

    private func collectSubscript(_ decl: AST.SubscriptDecl) {
        guard let symbol = decl.symbol else {
            return
        }
        let getterSymbol = symbol.getter
        let functionType = getterSymbol.functionType
        let returnType = functionType.map { gen.typeLower.lower($0.returnType) }
            ?? gen.registry.voidType()
        let cnameOverride = cname(decl.attributes)
        let name = cnameOverride ?? gen.mangler.mangleFunctionName(
            getterSymbol, baseName: "subscript",
            returnType: functionType?.returnType ?? TrussType.VoidType.INSTANCE,
            modulePath: gen.modulePathStack
        )
        createFunction(
            getterSymbol, name: name, returnType: returnType,
            parameters: decl.parameters, symbolType: getterSymbol
        )
        if let setterSymbol = symbol.setter,
           let owner = ownerSymbol(getterSymbol),
           let ownerType = owner.typeId.flatMap({ context.typeTable[$0] })
        {
            let selfType = gen.typeLower.lower(ownerType)
            let setterReturn = gen.registry.voidType()
            let setterName = cnameOverride.map { $0 + "Setter" }
                ?? gen.mangler.mangleFunctionName(
                    setterSymbol, baseName: "subscriptSetter",
                    returnType: TrussType.VoidType.INSTANCE,
                    modulePath: gen.modulePathStack
                )
            var tirParameters: [TIR.Parameter] = []
            var selfKind: Symbol.FunctionSymbol.Kind?
            if setterSymbol.kind != .StaticMethod {
                tirParameters.append(TIR.Parameter(ty: selfType.id, name: "self"))
                selfKind = setterSymbol.kind
            }
            tirParameters.append(contentsOf: decl.parameters.enumerated().map { index, parameter in
                let ty = setterSymbol.functionType?.parameters[safe: index].map {
                    gen.typeLower.lower($0.type)
                }
                    ?? (parameter.typeExpression?.ty).map { gen.typeLower.lower($0) }
                    ?? gen.registry.voidType()
                return TIR.Parameter(ty: ty.id, name: parameter.name.value)
            })
            tirParameters.append(TIR.Parameter(ty: returnType.id, name: "newValue"))
            let setter = gen.currentModule!.addFunction(
                name: setterName, parameters: tirParameters, returnType: setterReturn.id,
                isVariadic: false, isExtern: false, callingConvention: nil,
                parameterOwnership: parameterConventions(selfKind: selfKind, count: tirParameters.count)
            )
            gen.functionsBySymbol[setterSymbol.id] = setter
        }
    }

    private func ownerSymbol(_ symbol: Symbol.FunctionSymbol) -> Symbol.NominalTypeSymbol? {
        guard let memberOf = symbol.memberOf else {
            return nil
        }
        return context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
    }

    @discardableResult
    private func createFunction(
        _ symbol: Symbol.FunctionSymbol?, name: String, returnType: TIRType.TIRType,
        parameters: [AST.FunctionDecl.Parameter] = [], symbolType: Symbol.FunctionSymbol? = nil,
        isVariadic: Bool = false, isExtern: Bool = false, callingConvention: String? = nil
    ) -> TIR.Function {
        var tirParameters: [TIR.Parameter] = []
        var selfKind: Symbol.FunctionSymbol.Kind?
        if let memberOf = symbol?.memberOf, (symbol?.kind ?? .StaticMethod) != .StaticMethod,
           let owner = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
           let typeId = owner.typeId, let type = context.typeTable[typeId]
        {
            let selfType = gen.registry.addressType(pointee: gen.typeLower.lower(type).id)
            tirParameters.append(TIR.Parameter(ty: selfType.id, name: "self"))
            selfKind = symbol?.kind
        }
        tirParameters.append(contentsOf: parameters.enumerated().map { index, parameter in
            let ty = symbolType?.functionType?.parameters[safe: index].map { gen.typeLower.lower($0.type) }
                ?? (parameter.typeExpression?.ty).map { gen.typeLower.lower($0) }
                ?? gen.registry.voidType()
            return TIR.Parameter(ty: ty.id, name: parameter.name.value)
        })
        let tirReturnType: TIRType.TIRType
        if let throwsType = throwingErrorType(symbol) {
            let errorType = gen.typeLower.lower(throwsType)
            tirReturnType = gen.registry.tupleType(elements: [
                .init(label: "ok", type: returnType.id),
                .init(label: "err", type: errorType.id),
            ])
        } else {
            tirReturnType = returnType
        }
        let function = gen.currentModule!.addFunction(
            name: name, parameters: tirParameters, returnType: tirReturnType.id,
            isVariadic: isVariadic, isExtern: isExtern, callingConvention: callingConvention,
            parameterOwnership: parameterConventions(selfKind: selfKind, count: tirParameters.count)
        )
        if let symbol {
            gen.functionsBySymbol[symbol.id] = function
        }
        return function
    }

    private func throwingErrorType(_ symbol: Symbol.FunctionSymbol?) -> TrussType.TrussType? {
        guard symbol?.functionType?.isThrowing == true else {
            return nil
        }
        return symbol?.functionType?.throwsTypes.first
    }

    private func collectVariable(_ decl: AST.VariableDecl) {
        guard let symbol = decl.symbol else {
            return
        }
        let isStatic = decl.modifiers.contains { modifier in
            if case .Static = modifier.kind {
                return true
            }
            return false
        }
        if isStatic {
            gen.staticVariableSymbols.insert(symbol.id)
        }
        collectVariableAccessors(decl, symbol: symbol, isStatic: isStatic)
    }

    private func collectVariableAccessors(
        _ decl: AST.VariableDecl, symbol: Symbol.VariableSymbol, isStatic: Bool
    ) {
        guard let memberOf = symbol.memberOf,
              let owner = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
              let ownerType = owner.typeId.flatMap({ context.typeTable[$0] })
        else {
            return
        }
        let selfType = gen.registry.addressType(pointee: gen.typeLower.lower(ownerType).id)
        let valueType = symbol.type.map { gen.typeLower.lower($0) }
            ?? (decl.initializer?.ty).map { gen.typeLower.lower($0) }
            ?? gen.registry.voidType()
        let cnameOverride = cname(decl.attributes)
        for accessor in decl.accessors {
            guard let accessorSymbol = symbol.accessors[accessor.kind],
                  gen.functionsBySymbol[accessorSymbol.id] == nil
            else {
                continue
            }
            let suffix: String
            let returnType: TIRType.TIRType
            var parameters: [TIR.Parameter] = isStatic ? [] : [TIR.Parameter(ty: selfType.id, name: "self")]
            let selfKind: Symbol.FunctionSymbol.Kind? = isStatic ? nil : accessorSymbol.kind
            switch accessor.kind {
            case .Get:
                suffix = "Getter"
                returnType = valueType
            case .Set:
                suffix = "Setter"
                returnType = gen.registry.voidType()
                parameters.append(TIR.Parameter(
                    ty: valueType.id, name: accessor.parameterName?.value ?? "newValue"
                ))
            case .WillSet:
                suffix = "WillSet"
                returnType = gen.registry.voidType()
                parameters.append(TIR.Parameter(
                    ty: valueType.id, name: accessor.parameterName?.value ?? "newValue"
                ))
            case .DidSet:
                suffix = "DidSet"
                returnType = gen.registry.voidType()
                parameters.append(TIR.Parameter(
                    ty: valueType.id, name: accessor.parameterName?.value ?? "oldValue"
                ))
            }
            let name = cnameOverride.map { $0 + suffix } ?? gen.mangler.mangleAccessorName(
                symbol, suffix: suffix,
                returnType: accessor.kind == .Get
                    ? (symbol.type ?? TrussType.VoidType.INSTANCE) : TrussType.VoidType.INSTANCE,
                modulePath: gen.modulePathStack
            )
            gen.functionsBySymbol[accessorSymbol.id] = gen.currentModule!.addFunction(
                name: name, parameters: parameters, returnType: returnType.id,
                isVariadic: false, isExtern: false, callingConvention: nil,
                parameterOwnership: parameterConventions(selfKind: selfKind, count: parameters.count)
            )
        }
    }

    private func createGlobal(_ variableDecl: AST.VariableDecl, symbol: Symbol.VariableSymbol) {
        guard let currentModule = gen.currentModule else {
            fatalError("unreachable")
        }
        guard gen.globalsBySymbol[symbol.id] == nil else {
            fatalError()
        }
        let type = symbol.type.map { gen.typeLower.lower($0) }
            ?? (variableDecl.initializer?.ty).map { gen.typeLower.lower($0) }
            ?? gen.registry.voidType()
        let name = cname(variableDecl.attributes) ?? gen.mangler.mangleGlobalName(
            symbol, modulePath: gen.modulePathStack
        )
        let global = currentModule.addGlobal(
            name: name,
            type: type.id,
            isExtern: !gen.externContextStack.isEmpty && variableDecl.initializer == nil,
            hasInitializer: variableDecl.initializer != nil
        )
        gen.globalsBySymbol[symbol.id] = global
    }
}
