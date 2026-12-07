import Foundation

public struct InterfaceLoader {
    private let context: Context
    public init(context: Context) { self.context = context }

    @discardableResult
    public func load(_ interface: ModuleInterface) -> Symbol.PackageSymbol {
        if let existing = context.name2Package[interface.name] {
            return existing
        }
        let package = Symbol.PackageSymbol(id: context.nextSymbolId, name: interface.name)
        context.register(packageSymbol: package)
        loadScope(interface.root, into: package.scope, package: package)
        return package
    }

    private func loadScope(
        _ scope: InterfaceScope, into scope_: Scope, package: Symbol.PackageSymbol,
        owner: Symbol.NominalTypeSymbol? = nil
    ) {
        for m in scope.modules {
            let mod = Symbol.ModuleSymbol(id: context.nextSymbolId, name: m.name)
            mod.packageId = package.id
            context.register(symbol: mod)
            scope_.registerModule(mod)
            loadScope(m.scope, into: mod.scope, package: package)
        }
        for type in scope.types {
            loadType(type, into: scope_, package: package)
        }
        for value in scope.values {
            loadValue(value, into: scope_, package: package, owner: owner)
        }
    }

    private func loadType(_ t: InterfaceType, into scope: Scope, package: Symbol.PackageSymbol) {
        switch t {
        case let .Nominal(n):
            let symbol: Symbol.NominalTypeSymbol = switch n.kind {
            case .StructType: Symbol.StructSymbol(id: context.nextSymbolId, name: n.name)
            case .ClassType: Symbol.ClassSymbol(id: context.nextSymbolId, name: n.name)
            case .EnumType: Symbol.EnumSymbol(id: context.nextSymbolId, name: n.name)
            case .ProtocolType: Symbol.ProtocolSymbol(id: context.nextSymbolId, name: n.name)
            case .ActorType: Symbol.ActorSymbol(id: context.nextSymbolId, name: n.name)
            }
            symbol.access = .Public
            symbol.packageId = package.id

            for conf in n.conformances {
                if let proto = context.name2Package.values.compactMap({ $0.scope.types[conf] }).first as? Symbol
                    .ProtocolSymbol
                {
                    symbol.conformances.append(proto)
                }
            }
            context.register(symbol: symbol)
            let type = makeNominalType(n.kind, id: context.nextTypeId, name: n.name)
            type.symbol = symbol
            symbol.typeId = type.id
            context.register(type: type)
            scope.registerType(symbol, at: syntheticToken(n.name), context: context)
            for c in n.cases {
                let caseSymbol = Symbol.CaseSymbol(id: context.nextSymbolId, name: c.name)
                caseSymbol.access = .Public
                caseSymbol.packageId = package.id
                caseSymbol.associatedTypes = c.associatedTypes.map(makeTypeRef)
                caseSymbol.associatedLabels = c.associatedTypes.map { _ in nil }
                context.register(symbol: caseSymbol)
                symbol.scope.values[c.name, default: []].append(caseSymbol)
            }
            loadScope(n.scope, into: symbol.scope, package: package, owner: symbol)
        case let .TypeAlias(a):
            let symbol = Symbol.TypeAliasSymbol(id: context.nextSymbolId, name: a.name)
            symbol.access = .Public
            symbol.packageId = package.id
            symbol.targetType = a.target.map(makeTypeRef)
            context.register(symbol: symbol)
            scope.registerType(symbol, at: syntheticToken(a.name), context: context)
        case let .AssociatedType(s):
            let symbol = Symbol.AssociatedTypeSymbol(id: context.nextSymbolId, name: s.name)
            symbol.access = .Public
            symbol.packageId = package.id
            context.register(symbol: symbol)
            scope.registerType(symbol, at: syntheticToken(s.name), context: context)
        case let .Builtin(s):
            let symbol = Symbol.BuiltinTypeSymbol(id: context.nextSymbolId, name: s.name)
            symbol.access = .Public
            symbol.packageId = package.id
            context.register(symbol: symbol)
            scope.registerType(symbol, at: syntheticToken(s.name), context: context)
        case let .GenericParam(s):
            let symbol = Symbol.GenericParamSymbol(id: context.nextSymbolId, name: s.name)
            symbol.access = .Public
            symbol.packageId = package.id
            context.register(symbol: symbol)
            scope.registerType(symbol, at: syntheticToken(s.name), context: context)
        }
    }

    private func makeNominalType(_ kind: InterfaceNominalKind, id: Id.ASTTypeId, name: String) -> TrussType
        .NominalType
    {
        switch kind {
        case .StructType: context.structType(id: id, name: name)
        case .ClassType: context.classType(id: id, name: name)
        case .EnumType: context.enumType(id: id, name: name)
        case .ProtocolType: context.protocolType(id: id, name: name)
        case .ActorType: context.actorType(id: id, name: name)
        }
    }

    private func loadValue(
        _ v: InterfaceValue, into scope: Scope, package: Symbol.PackageSymbol,
        owner: Symbol.NominalTypeSymbol?
    ) {
        switch v {
        case let .Function(f):
            let signature = Symbol.FunctionSignature(
                labels: f.labels, hasDefaults: f.hasDefaults, isVararg: f.isVararg, isVariadic: f.isVariadic
            )
            let symbol = Symbol.FunctionSymbol(
                id: context.nextSymbolId,
                name: f.name,
                locals: [],
                scope: scope,
                signature: signature,
                kind: functionKind(f.kind)
            )
            symbol.access = .Public
            symbol.packageId = package.id
            symbol.functionType = f.functionType.flatMap { makeTypeRef($0) as? TrussType.FunctionType }
            context.register(symbol: symbol)
            scope.registerValue(symbol, at: syntheticToken(f.name), context: context)
        case let .Variable(x):
            let symbol = Symbol.VariableSymbol(
                kind: variableKind(x.kind), id: context.nextSymbolId, name: x.name
            )
            symbol.access = .Public
            symbol.packageId = package.id
            symbol.type = x.type.map(makeTypeRef)
            symbol.isMutable = x.isMutable
            symbol.hasMutableContents = x.hasMutableContents
            symbol.memberOf = owner?.id
            context.register(symbol: symbol)
            loadAccessors(x, property: symbol, owner: owner)
            scope.registerValue(symbol, at: syntheticToken(x.name), context: context)
        }
    }

    private func loadAccessors(
        _ x: InterfaceVariable, property: Symbol.VariableSymbol, owner: Symbol.NominalTypeSymbol?
    ) {
        guard let valueType = property.type else {
            return
        }
        let isStatic = property.kind == .StaticProperty
        let selfType = isStatic ? nil : owner?.typeId.flatMap { context.typeTable[$0] }
        for kind in x.accessors {
            let accessorKind = accessorKind(kind)
            let isGetter = accessorKind == .Get
            let symbol = Symbol.FunctionSymbol(
                id: context.nextSymbolId, name: x.name, locals: [], scope: Scope(),
                signature: isGetter
                    ? Symbol.FunctionSignature(labels: [], hasDefaults: [], isVararg: [], isVariadic: false)
                    : Symbol.FunctionSignature(
                        labels: [nil], hasDefaults: [false], isVararg: [false], isVariadic: false
                    ),
                kind: isStatic ? .StaticMethod : .Method
            )
            symbol.access = .Public
            symbol.packageId = property.packageId
            symbol.memberOf = owner?.id
            symbol.functionType = context.functionType(
                selfType: selfType,
                parameters: isGetter
                    ? [] : [TrussType.FunctionType.Parameter(label: nil, type: valueType)],
                returnType: isGetter ? valueType : TrussType.VoidType.INSTANCE
            )
            context.register(symbol: symbol)
            property.accessors[accessorKind] = symbol
        }
    }

    private func accessorKind(_ kind: InterfaceAccessorKind) -> AST.Accessor.Kind {
        switch kind {
        case .Get: .Get
        case .Set: .Set
        case .WillSet: .WillSet
        case .DidSet: .DidSet
        }
    }

    private func variableKind(_ kind: InterfaceVariableKind) -> Symbol.VariableSymbol.Kind {
        switch kind {
        case .Global: .Global
        case .Property: .Property
        case .StaticProperty: .StaticProperty
        }
    }

    private func functionKind(_ kind: InterfaceFunctionKind) -> Symbol.FunctionSymbol.Kind {
        switch kind {
        case .Function: .Function
        case .Method: .Method
        case .StaticMethod: .StaticMethod
        case .Initializer: .Initializer
        case .Deinitializer: .Deinitializer
        }
    }

    private func syntheticToken(_ name: String) -> Token {
        Token(value: name, kind: .Identifier(nil), pos: Position(pos: 0, line: 1, col: 1, len: 1), id: Id.SourceId(0))
    }

    public func makeTypeRef(_ ref: InterfaceTypeRef) -> TrussType.TrussType {
        switch ref {
        case .Void: return TrussType.VoidType.INSTANCE
        case .Never: return TrussType.NeverType.INSTANCE
        case .Error: return TrussType.ErrorType.INSTANCE
        case let .Builtin(n): return context.builtinType(n)
        case let .Nominal(n, _):
            if let proto = findProtocol(n) {
                let t = context.protocolType(id: proto.typeId ?? context.nextTypeId, name: n)
                t.symbol = proto
                if proto.typeId == nil {
                    context.register(type: t); proto.typeId = t.id
                }
                return t
            }
            let t = context.structType(id: context.nextTypeId, name: n)
            return t
        case let .Pointer(p, nn): return context.pointerType(makeTypeRef(p), isNonnull: nn)
        case let .Tuple(els):
            return context.tupleType(els.map {
                TrussType.TupleType.Element(label: $0.label, type: makeTypeRef($0.type))
            })
        case let .Function(f):
            return context.functionType(
                parameters: f.parameters.map { TrussType.FunctionType.Parameter(
                    label: $0.label,
                    type: makeTypeRef($0.type)
                ) },
                isVariadic: f.isVariadic, isAsync: f.isAsync, isThrowing: f.isThrowing,
                throwsTypes: f.throwsTypes.map(makeTypeRef), returnType: makeTypeRef(f.returnType)
            )
        case let .Closure(c):
            return context.closureType(
                parameters: c.parameters.map { TrussType.ClosureType.Parameter(
                    label: $0.label,
                    type: makeTypeRef($0.type)
                ) },
                isVariadic: c.isVariadic, isAsync: c.isAsync, isThrowing: c.isThrowing,
                throwsTypes: c.throwsTypes.map(makeTypeRef), returnType: makeTypeRef(c.returnType)
            )
        case let .Composition(m): return context.compositionType(m.map(makeTypeRef))
        case let .Variadic(b): return context.variadicType(makeTypeRef(b))
        case let .GenericParam(n): return context.genericParamType(n)
        case let .TypeVariable(i): return context.typeVariableType(Id.TypeVariableId(UInt64(i)))
        case let .Application(base, args):
            return context.applicationType(base: makeTypeRef(base), arguments: args.map(makeTypeRef))
        case let .Sort(level): return context.sortType(trussLevel(level))
        case let .Pi(name, domain, codomain):
            return context.piType(binderName: name, domain: makeTypeRef(domain), codomain: makeTypeRef(codomain))
        case let .Sigma(name, domain, codomain):
            return context.sigmaType(binderName: name, domain: makeTypeRef(domain), codomain: makeTypeRef(codomain))
        case let .BoundVariable(index): return context.boundVariableType(index)
        case let .Lambda(name, body): return context.lambdaType(binderName: name, body: makeTypeRef(body))
        case let .Literal(literal): return context.literalType(trussLiteral(literal))
        case let .Constant(symbol): return context.constantType(symbol.map { Id.SymbolId($0) })
        }
    }

    private func trussLevel(_ level: InterfaceLevel) -> TrussType.Level {
        switch level {
        case .Zero:
            return .Zero
        case let .Succ(inner):
            return .Succ(trussLevel(inner))
        case let .Max(lhs, rhs):
            return .Max(trussLevel(lhs), trussLevel(rhs))
        case let .IMax(lhs, rhs):
            return .IMax(trussLevel(lhs), trussLevel(rhs))
        case let .Param(name, symbolId):
            guard let name, let symbolId else {
                return .Param(nil)
            }
            return .Param(Symbol.GenericParamSymbol(id: Id.SymbolId(symbolId), name: name))
        case let .Meta(id):
            return .Meta(Id.TypeVariableId(id))
        }
    }

    private func trussLiteral(_ literal: InterfaceLiteral) -> TrussType.LiteralType.Value {
        switch literal {
        case let .Int(value):
            return .Int(value)
        case let .Bool(value):
            return .Bool(value)
        case let .Char(value):
            return .Char(Character(UnicodeScalar(value).map(String.init) ?? " "))
        case let .Float(value):
            return .Float(Double(bitPattern: value))
        case let .String(value):
            return .String(value)
        }
    }

    private func findProtocol(_ name: String) -> Symbol.ProtocolSymbol? {
        for package in context.name2Package.values {
            if let s = package.scope.types[name] as? Symbol.ProtocolSymbol {
                return s
            }
        }
        return nil
    }
}
