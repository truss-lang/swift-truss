import Foundation

public struct InterfaceExtractor {
    private let context: Context
    public init(context: Context) { self.context = context }

    public func extract(from program: AST.Program) -> ModuleInterface {
        let name = program.packageSymbol?.name ?? program.packageName
        let root: InterfaceScope =
            if let package = program.packageSymbol {
                extractScope(package.scope)
            } else {
                InterfaceScope()
            }
        return ModuleInterface(name: name, root: root)
    }

    private func extractScope(_ scope: Scope) -> InterfaceScope {
        var modules: [InterfaceModule] = []
        for (name, mod) in scope.modules.sorted(by: { $0.key < $1.key }) {
            modules.append(InterfaceModule(name: name, scope: extractScope(mod.scope)))
        }
        var types: [InterfaceType] = []
        for (name, symbol) in scope.types.sorted(by: { $0.key < $1.key }) {
            if !isExported(symbol) {
                continue
            }
            if let t = extractType(name, symbol) {
                types.append(t)
            }
        }
        var values: [InterfaceValue] = []
        for (name, symbols) in scope.values.sorted(by: { $0.key < $1.key }) {
            for symbol in symbols {
                if !isExported(symbol) {
                    continue
                }
                if let v = extractValue(name, symbol) {
                    values.append(v)
                }
            }
        }
        return InterfaceScope(modules: modules, types: types, values: values)
    }

    private func isExported(_ symbol: Symbol.Symbol) -> Bool {
        symbol.access == .Open || symbol.access == .Public
    }

    private func extractType(_ name: String, _ symbol: Symbol.Symbol) -> InterfaceType? {
        switch symbol {
        case let s as Symbol.StructSymbol:
            return .Nominal(extractNominal(s, kind: .StructType))
        case let s as Symbol.ClassSymbol:
            var n = extractNominal(s, kind: .ClassType)
            n.superclass = s.superclass?.name
            return .Nominal(n)
        case let s as Symbol.EnumSymbol:
            return .Nominal(extractNominal(s, kind: .EnumType))
        case let s as Symbol.ProtocolSymbol:
            return .Nominal(extractNominal(s, kind: .ProtocolType))
        case let s as Symbol.ActorSymbol:
            return .Nominal(extractNominal(s, kind: .ActorType))
        case let s as Symbol.TypeAliasSymbol:
            return .TypeAlias(InterfaceTypealias(name: s.name, target: s.targetType.map(typeRef)))
        case let s as Symbol.AssociatedTypeSymbol:
            return .AssociatedType(InterfaceSimple(name: s.name))
        case let s as Symbol.BuiltinTypeSymbol:
            return .Builtin(InterfaceSimple(name: s.name))
        default:
            return nil
        }
    }

    private func extractNominal(_ s: Symbol.NominalTypeSymbol, kind: InterfaceNominalKind) -> InterfaceNominal {
        let conformances = s.conformances.map(\.name)
        let cases = extractCases(from: s)
        return InterfaceNominal(
            kind: kind, name: s.name, conformances: conformances, superclass: nil,
            cases: cases, scope: extractScope(s.scope)
        )
    }

    private func extractCases(from symbol: Symbol.NominalTypeSymbol) -> [InterfaceCase] {
        var result: [InterfaceCase] = []
        for (_, values) in symbol.scope.values.sorted(by: { $0.key < $1.key }) {
            for value in values {
                guard let caseSymbol = value as? Symbol.CaseSymbol else {
                    continue
                }
                result.append(
                    InterfaceCase(
                        name: caseSymbol.name,
                        associatedTypes: caseSymbol.associatedTypes.map(typeRef)
                    )
                )
            }
        }
        return result
    }

    private func extractValue(_ name: String, _ symbol: Symbol.Symbol) -> InterfaceValue? {
        switch symbol {
        case let f as Symbol.FunctionSymbol:
            let labels = f.signature.labels
            let defs = f.signature.hasDefaults
            let vars = f.signature.isVararg
            return .Function(InterfaceFunction(
                name: f.name, labels: labels, hasDefaults: defs, isVararg: vars,
                isVariadic: f.signature.isVariadic,
                kind: functionKind(f.kind),
                functionType: f.functionType.map(typeRef)
            ))
        case let v as Symbol.VariableSymbol:
            return .Variable(InterfaceVariable(
                name: v.name, isMutable: v.isMutable,
                hasMutableContents: v.hasMutableContents, kind: variableKind(v.kind),
                type: v.type.map(typeRef), accessors: accessorKinds(v)
            ))
        default:
            return nil
        }
    }

    private func accessorKinds(_ variable: Symbol.VariableSymbol) -> [InterfaceAccessorKind] {
        variable.accessors.keys.map { kind in
            switch kind {
            case .Get: InterfaceAccessorKind.Get
            case .Set: InterfaceAccessorKind.Set
            case .WillSet: InterfaceAccessorKind.WillSet
            case .DidSet: InterfaceAccessorKind.DidSet
            }
        }.sorted { $0.rawValue < $1.rawValue }
    }

    private func variableKind(_ kind: Symbol.VariableSymbol.Kind) -> InterfaceVariableKind {
        switch kind {
        case .Global: .Global
        case .Property: .Property
        case .StaticProperty: .StaticProperty
        case .Local, .Free: .Global
        }
    }

    private func functionKind(_ kind: Symbol.FunctionSymbol.Kind) -> InterfaceFunctionKind {
        switch kind {
        case .Function: .Function
        case .Method: .Method
        case .StaticMethod: .StaticMethod
        case .Initializer: .Initializer
        case .Deinitializer: .Deinitializer
        }
    }

    public func typeRef(_ type: TrussType.TrussType) -> InterfaceTypeRef {
        switch type {
        case is TrussType.VoidType: .Void
        case is TrussType.NeverType: .Never
        case is TrussType.ErrorType: .Error
        case let b as TrussType.BuiltinType: .Builtin(b.name)
        case let p as TrussType.PointerType: .Pointer(typeRef(p.pointee), p.isNonnull)
        case let t as TrussType.TupleType:
            .Tuple(t.elements.map { InterfaceTupleElement(label: $0.label, type: typeRef($0.type)) })
        case let f as TrussType.FunctionType:
            .Function(InterfaceFunctionType(
                parameters: f.parameters.map { InterfaceTupleElement(label: $0.label, type: typeRef($0.type)) },
                isVariadic: f.isVariadic, isAsync: f.isAsync, isThrowing: f.isThrowing,
                throwsTypes: f.throwsTypes.map(typeRef), returnType: typeRef(f.returnType)
            ))
        case let c as TrussType.ClosureType:
            .Closure(InterfaceClosureType(
                parameters: c.parameters.map { InterfaceTupleElement(label: $0.label, type: typeRef($0.type)) },
                isVariadic: c.isVariadic, isAsync: c.isAsync, isThrowing: c.isThrowing,
                throwsTypes: c.throwsTypes.map(typeRef), returnType: typeRef(c.returnType)
            ))
        case let n as TrussType.NominalType:
            .Nominal(n.name, [])
        case let application as TrussType.ApplicationType:
            if let base = application.base as? TrussType.NominalType {
                .Nominal(base.name, application.arguments.map(typeRef))
            } else {
                .Application(typeRef(application.base), application.arguments.map(typeRef))
            }
        case let c as TrussType.CompositionType:
            .Composition(c.members.map(typeRef))
        case let v as TrussType.VariadicType:
            .Variadic(typeRef(v.base))
        case let gp as TrussType.GenericParamType:
            .GenericParam(gp.name)
        case let tv as TrussType.TypeVariableType:
            .TypeVariable(Int(tv.id.id))
        case let sort as TrussType.SortType:
            .Sort(interfaceLevel(sort.level))
        case let pi as TrussType.PiType:
            .Pi(pi.binderName, typeRef(pi.domain), typeRef(pi.codomain))
        case let sigma as TrussType.SigmaType:
            .Sigma(sigma.binderName, typeRef(sigma.domain), typeRef(sigma.codomain))
        case let boundVariable as TrussType.BoundVariableType:
            .BoundVariable(boundVariable.index)
        case let lambda as TrussType.LambdaType:
            .Lambda(lambda.binderName, typeRef(lambda.body))
        case let literal as TrussType.LiteralType:
            .Literal(interfaceLiteral(literal.value))
        case let constant as TrussType.ConstantType:
            .Constant(constant.symbol?.id)
        default:
            .Builtin("unknown")
        }
    }

    private func interfaceLevel(_ level: TrussType.Level) -> InterfaceLevel {
        switch level {
        case .Zero:
            .Zero
        case let .Succ(inner):
            .Succ(interfaceLevel(inner))
        case let .Max(lhs, rhs):
            .Max(interfaceLevel(lhs), interfaceLevel(rhs))
        case let .IMax(lhs, rhs):
            .IMax(interfaceLevel(lhs), interfaceLevel(rhs))
        case let .Param(symbol):
            .Param(symbol?.name, symbol?.id.id)
        case let .Meta(id):
            .Meta(id.id)
        }
    }

    private func interfaceLiteral(_ value: TrussType.LiteralType.Value) -> InterfaceLiteral {
        switch value {
        case let .Int(intValue):
            .Int(intValue)
        case let .Bool(boolValue):
            .Bool(boolValue)
        case let .Char(charValue):
            .Char(charValue.unicodeScalars.first?.value ?? 0)
        case let .Float(floatValue):
            .Float(floatValue.bitPattern)
        case let .String(stringValue):
            .String(stringValue)
        }
    }
}
