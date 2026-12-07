import Foundation

enum NominalKind: Hashable {
    case StructType
    case ClassType
    case EnumType
    case ProtocolType
    case ActorType
}

indirect enum LevelKey: Hashable {
    case Zero
    case Succ(LevelKey)
    case Max(LevelKey, LevelKey)
    case IMax(LevelKey, LevelKey)
    case Param(Id.SymbolId?, String?)
    case Meta(Id.TypeVariableId)
}

struct CallableShape: Hashable {
    let selfType: ObjectIdentifier?
    let labels: [String?]
    let parameterTypes: [ObjectIdentifier]
    let isVariadic: Bool
    let isAsync: Bool
    let isThrowing: Bool
    let throwsTypes: [ObjectIdentifier]
    let returnType: ObjectIdentifier
}

enum TypeKey: Hashable {
    case Nominal(NominalKind, Id.ASTTypeId, String)
    case Pointer(ObjectIdentifier, Bool)
    case Tuple([String?], [ObjectIdentifier])
    case Function(CallableShape)
    case Closure(CallableShape)
    case Composition([ObjectIdentifier])
    case Variadic(ObjectIdentifier)
    case Application(ObjectIdentifier, [ObjectIdentifier])
    case TypeVariable(Id.TypeVariableId, String?)
    case GenericParam(String, Id.SymbolId?)
    case Builtin(String)
    case Sort(LevelKey)
    case Pi(ObjectIdentifier, ObjectIdentifier)
    case Sigma(ObjectIdentifier, ObjectIdentifier)
    case BoundVariable(Int)
    case Lambda(ObjectIdentifier)
    case Literal(TrussType.LiteralType.Value)
    case Constant(Id.SymbolId?)
}

extension TrussType.Level {
    var internKey: LevelKey {
        switch self {
        case .Zero:
            .Zero
        case let .Succ(inner):
            .Succ(inner.internKey)
        case let .Max(lhs, rhs):
            .Max(lhs.internKey, rhs.internKey)
        case let .IMax(lhs, rhs):
            .IMax(lhs.internKey, rhs.internKey)
        case let .Param(symbol):
            .Param(symbol?.id, symbol?.name)
        case let .Meta(id):
            .Meta(id)
        }
    }
}

public extension Context {
    func structType(id: Id.ASTTypeId, name: String) -> TrussType.StructType {
        intern(.Nominal(.StructType, id, name)) {
            TrussType.StructType(id: id, name: name)
        }
    }

    func classType(id: Id.ASTTypeId, name: String) -> TrussType.ClassType {
        intern(.Nominal(.ClassType, id, name)) {
            TrussType.ClassType(id: id, name: name)
        }
    }

    func enumType(id: Id.ASTTypeId, name: String) -> TrussType.EnumType {
        intern(.Nominal(.EnumType, id, name)) {
            TrussType.EnumType(id: id, name: name)
        }
    }

    func protocolType(id: Id.ASTTypeId, name: String) -> TrussType.ProtocolType {
        intern(.Nominal(.ProtocolType, id, name)) {
            TrussType.ProtocolType(id: id, name: name)
        }
    }

    func actorType(id: Id.ASTTypeId, name: String) -> TrussType.ActorType {
        intern(.Nominal(.ActorType, id, name)) {
            TrussType.ActorType(id: id, name: name)
        }
    }

    func pointerType(_ pointee: TrussType.TrussType, isNonnull: Bool = false) -> TrussType.PointerType {
        intern(.Pointer(ObjectIdentifier(pointee), isNonnull)) {
            TrussType.PointerType(pointee, isNonnull: isNonnull)
        }
    }

    func tupleType(_ elements: [TrussType.TupleType.Element]) -> TrussType.TupleType {
        intern(.Tuple(elements.map(\.label), elements.map { ObjectIdentifier($0.type) })) {
            TrussType.TupleType(elements)
        }
    }

    func functionType(
        selfType: TrussType.TrussType? = nil,
        parameters: [TrussType.FunctionType.Parameter],
        isVariadic: Bool = false,
        isAsync: Bool = false,
        isThrowing: Bool = false,
        throwsTypes: [TrussType.TrussType] = [],
        returnType: TrussType.TrussType = TrussType.VoidType.INSTANCE,
    ) -> TrussType.FunctionType {
        let shape = callableShape(
            selfType: selfType, parameters: parameters.map { ($0.label, $0.type) },
            isVariadic: isVariadic, isAsync: isAsync, isThrowing: isThrowing,
            throwsTypes: throwsTypes, returnType: returnType,
        )
        return intern(.Function(shape)) {
            TrussType.FunctionType(
                selfType: selfType, parameters: parameters, isVariadic: isVariadic, isAsync: isAsync,
                isThrowing: isThrowing, throwsTypes: throwsTypes, returnType: returnType,
            )
        }
    }

    func closureType(
        selfType: TrussType.TrussType? = nil,
        parameters: [TrussType.ClosureType.Parameter],
        isVariadic: Bool = false,
        isAsync: Bool = false,
        isThrowing: Bool = false,
        throwsTypes: [TrussType.TrussType] = [],
        returnType: TrussType.TrussType = TrussType.VoidType.INSTANCE,
    ) -> TrussType.ClosureType {
        let shape = callableShape(
            selfType: selfType, parameters: parameters.map { ($0.label, $0.type) },
            isVariadic: isVariadic, isAsync: isAsync, isThrowing: isThrowing,
            throwsTypes: throwsTypes, returnType: returnType,
        )
        return intern(.Closure(shape)) {
            TrussType.ClosureType(
                selfType: selfType, parameters: parameters, isVariadic: isVariadic, isAsync: isAsync,
                isThrowing: isThrowing, throwsTypes: throwsTypes, returnType: returnType,
            )
        }
    }

    func compositionType(_ members: [TrussType.TrussType]) -> TrussType.CompositionType {
        intern(.Composition(members.map { ObjectIdentifier($0) })) {
            TrussType.CompositionType(members)
        }
    }

    func variadicType(_ base: TrussType.TrussType) -> TrussType.VariadicType {
        intern(.Variadic(ObjectIdentifier(base))) {
            TrussType.VariadicType(base)
        }
    }

    func applicationType(
        base: TrussType.TrussType, arguments: [TrussType.TrussType],
    ) -> TrussType.ApplicationType {
        intern(.Application(ObjectIdentifier(base), arguments.map { ObjectIdentifier($0) })) {
            TrussType.ApplicationType(base: base, arguments: arguments)
        }
    }

    func typeVariableType(_ id: Id.TypeVariableId, _ name: String? = nil) -> TrussType.TypeVariableType {
        intern(.TypeVariable(id, name)) {
            TrussType.TypeVariableType(id, name)
        }
    }

    func genericParamType(
        _ name: String, _ symbol: Symbol.GenericParamSymbol? = nil,
    ) -> TrussType.GenericParamType {
        intern(.GenericParam(name, symbol?.id)) {
            TrussType.GenericParamType(name, symbol)
        }
    }

    func builtinType(_ name: String) -> TrussType.BuiltinType {
        intern(.Builtin(name)) {
            TrussType.BuiltinType(name)
        }
    }

    func sortType(_ level: TrussType.Level) -> TrussType.SortType {
        intern(.Sort(level.internKey)) {
            TrussType.SortType(level)
        }
    }

    func piType(
        binderName: String? = nil, domain: TrussType.TrussType, codomain: TrussType.TrussType,
    ) -> TrussType.PiType {
        intern(.Pi(ObjectIdentifier(domain), ObjectIdentifier(codomain))) {
            TrussType.PiType(binderName: binderName, domain: domain, codomain: codomain)
        }
    }

    func sigmaType(
        binderName: String? = nil, domain: TrussType.TrussType, codomain: TrussType.TrussType,
    ) -> TrussType.SigmaType {
        intern(.Sigma(ObjectIdentifier(domain), ObjectIdentifier(codomain))) {
            TrussType.SigmaType(binderName: binderName, domain: domain, codomain: codomain)
        }
    }

    func boundVariableType(_ index: Int) -> TrussType.BoundVariableType {
        intern(.BoundVariable(index)) {
            TrussType.BoundVariableType(index)
        }
    }

    func lambdaType(binderName: String? = nil, body: TrussType.TrussType) -> TrussType.LambdaType {
        intern(.Lambda(ObjectIdentifier(body))) {
            TrussType.LambdaType(binderName: binderName, body: body)
        }
    }

    func literalType(_ value: TrussType.LiteralType.Value) -> TrussType.LiteralType {
        intern(.Literal(value)) {
            TrussType.LiteralType(value)
        }
    }

    func constantType(_ symbol: Id.SymbolId?) -> TrussType.ConstantType {
        intern(.Constant(symbol)) {
            TrussType.ConstantType(symbol)
        }
    }
}

private extension Context {
    func callableShape(
        selfType: TrussType.TrussType?,
        parameters: [(String?, TrussType.TrussType)],
        isVariadic: Bool,
        isAsync: Bool,
        isThrowing: Bool,
        throwsTypes: [TrussType.TrussType],
        returnType: TrussType.TrussType,
    ) -> CallableShape {
        CallableShape(
            selfType: selfType.map { ObjectIdentifier($0) },
            labels: parameters.map(\.0),
            parameterTypes: parameters.map { ObjectIdentifier($0.1) },
            isVariadic: isVariadic,
            isAsync: isAsync,
            isThrowing: isThrowing,
            throwsTypes: throwsTypes.map { ObjectIdentifier($0) },
            returnType: ObjectIdentifier(returnType),
        )
    }
}
