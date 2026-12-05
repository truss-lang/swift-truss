import SwiftAbstract

public enum TrussType {
    @abstractClass
    public class TrussType {
        @abstractInit
        public init() {}
        public var text: String {
            "unknown"
        }
    }

    public final class VoidType: TrussType, @unchecked Sendable {
        public static let INSTANCE = VoidType()
        private override init() {}
        public override var text: String {
            "Void"
        }
    }

    public final class NeverType: TrussType, @unchecked Sendable {
        public static let INSTANCE = NeverType()
        private override init() {}
        public override var text: String {
            "Never"
        }
    }

    public final class ErrorType: TrussType, @unchecked Sendable {
        public static let INSTANCE = ErrorType()
        private override init() {}
        public override var text: String {
            "ErrorType"
        }
    }

    @abstractClass
    public class NominalType: TrussType {
        public let id: Id.ASTTypeId
        public let name: String
        public var symbol: Symbol.NominalTypeSymbol?
        @abstractInit
        public init(_ id: Id.ASTTypeId, _ name: String) {
            self.id = id
            self.name = name
        }
    }

    public final class StructType: NominalType {
        public var conformances: [ProtocolType] = []
        public init(id: Id.ASTTypeId, name: String) {
            super.init(id, name)
        }

        public override var text: String {
            "StructType(\"\(name)\")"
        }
    }

    public final class ClassType: NominalType {
        public var superclass: ClassType?
        public var conformances: [ProtocolType] = []
        public init(id: Id.ASTTypeId, name: String) {
            super.init(id, name)
        }

        public override var text: String {
            "ClassType(\"\(name)\")"
        }
    }

    public final class EnumType: NominalType {
        public var conformances: [ProtocolType] = []
        public init(id: Id.ASTTypeId, name: String) {
            super.init(id, name)
        }

        public override var text: String {
            "EnumType(\"\(name)\")"
        }
    }

    public final class ProtocolType: NominalType {
        public var conformances: [ProtocolType] = []
        public init(id: Id.ASTTypeId, name: String) {
            super.init(id, name)
        }

        public override var text: String {
            "ProtocolType(\"\(name)\")"
        }
    }

    public final class ActorType: NominalType {
        public var conformances: [ProtocolType] = []
        public init(id: Id.ASTTypeId, name: String) {
            super.init(id, name)
        }

        public override var text: String {
            "ActorType(\"\(name)\")"
        }
    }

    public final class PointerType: TrussType {
        public let pointee: TrussType
        public let isNonnull: Bool
        public init(_ pointee: TrussType, isNonnull: Bool = false) {
            self.pointee = pointee
            self.isNonnull = isNonnull
        }

        public override var text: String {
            "PointerType(pointee: \(pointee.text), isNonnull: \(isNonnull))"
        }
    }

    public final class TupleType: TrussType {
        public struct Element {
            public let label: String?
            public let type: TrussType
            public init(label: String?, type: TrussType) {
                self.label = label
                self.type = type
            }
        }

        public let elements: [Element]
        public init(_ elements: [Element]) {
            self.elements = elements
        }
    }

    public final class FunctionType: TrussType {
        public struct Parameter {
            public let label: String?
            public let type: TrussType
            public init(label: String?, type: TrussType) {
                self.label = label
                self.type = type
            }
        }

        public let selfType: TrussType?
        public let parameters: [Parameter]
        public let isVariadic: Bool
        public let isAsync: Bool
        public let isThrowing: Bool
        public let throwsTypes: [TrussType]
        public let returnType: TrussType
        public init(
            selfType: TrussType? = nil, parameters: [Parameter], isVariadic: Bool = false, isAsync: Bool = false,
            isThrowing: Bool = false, throwsTypes: [TrussType] = [], returnType: TrussType = VoidType.INSTANCE,
        ) {
            self.selfType = selfType
            self.parameters = parameters
            self.isVariadic = isVariadic
            self.isAsync = isAsync
            self.isThrowing = isThrowing
            self.throwsTypes = throwsTypes
            self.returnType = returnType
        }
    }

    public final class ClosureType: TrussType {
        public struct Parameter {
            public let label: String?
            public let type: TrussType
            public init(label: String?, type: TrussType) {
                self.label = label
                self.type = type
            }
        }

        public let selfType: TrussType?
        public let parameters: [Parameter]
        public let isVariadic: Bool
        public let isAsync: Bool
        public let isThrowing: Bool
        public let throwsTypes: [TrussType]
        public let returnType: TrussType
        public init(
            selfType: TrussType? = nil, parameters: [Parameter], isVariadic: Bool = false, isAsync: Bool = false,
            isThrowing: Bool = false, throwsTypes: [TrussType] = [], returnType: TrussType = VoidType.INSTANCE,
        ) {
            self.selfType = selfType
            self.parameters = parameters
            self.isVariadic = isVariadic
            self.isAsync = isAsync
            self.isThrowing = isThrowing
            self.throwsTypes = throwsTypes
            self.returnType = returnType
        }
    }

    public final class CompositionType: TrussType {
        public let members: [TrussType]
        public init(_ members: [TrussType]) {
            self.members = members
        }
    }

    public final class VariadicType: TrussType {
        public let base: TrussType
        public init(_ base: TrussType) {
            self.base = base
        }
    }

    public final class GenericInstantiation: TrussType {
        public let base: TrussType
        public let arguments: [TrussType]
        public init(base: TrussType, arguments: [TrussType]) {
            self.base = base
            self.arguments = arguments
        }
    }

    public final class TypeVariableType: TrussType {
        public let id: Id.TypeVariableId
        public let name: String?
        public var binding: TrussType?
        public init(_ id: Id.TypeVariableId, _ name: String? = nil) {
            self.id = id
            self.name = name
        }

        public override var text: String {
            "TypeVariableType(id: \(id.id)" + (name.map { ", name: \($0)" } ?? "") + ")"
        }
    }

    public final class ForallType: TrussType {
        public let parameters: [Symbol.GenericParamSymbol]
        public let body: TrussType
        public init(parameters: [Symbol.GenericParamSymbol], body: TrussType) {
            self.parameters = parameters
            self.body = body
        }
    }

    public final class GenericParamType: TrussType {
        public let name: String
        public let symbol: Symbol.GenericParamSymbol?
        public init(_ name: String, _ symbol: Symbol.GenericParamSymbol? = nil) {
            self.name = name
            self.symbol = symbol
        }
    }

    public final class BuiltinType: TrussType {
        public let name: String
        public init(_ name: String) {
            self.name = name
        }

        public override var text: String {
            "BuiltinType(\"\(name)\")"
        }
    }

    public final class CallType: TrussType {
        public let arguments: [AST.LabeledArgument]
        public let trailingClosures: [(Token?, AST.Closure)]
        public let returnType: TrussType
        public init(
            arguments: [AST.LabeledArgument],
            trailingClosures: [(Token?, AST.Closure)],
            returnType: TrussType,
        ) {
            self.arguments = arguments
            self.trailingClosures = trailingClosures
            self.returnType = returnType
        }
    }

    public final class SortType: TrussType {
        public let level: UInt64
        public init(level: UInt64) {
            self.level = level
        }
    }
    /*
     public final class VariableRefType: TrussType {}
     public final class IntLiteralType: TrussType { let value: Int }
     public final class BoolLit: TrussType { let value: Bool }
     public final class Ascription: TrussType { let expr: TrussType; let type: TrussType }
     */
}
