import SwiftBetterDiagnostic
import TrussCore

public final class TypeChecker: AST.Visitor {
    public enum State: CaseIterable {
        case CollectingTypealias
        case Checking
    }

    public var state: State = .CollectingTypealias
    private let context: Context
    private var stdTypeCache: [String: TrussType.TrussType] = [:]
    private var typealiasDecls: [Id.SymbolId: AST.TypeAliasDecl] = [:]
    private var resolvingTypealiases: Set<Id.SymbolId> = []
    private var functionReturnTypes: [TrussType.TrussType] = []
    private var scopeStack: [Scope] = []
    private var nextTypeVariableId: UInt64 = 0

    public init(context: Context) {
        self.context = context
    }

    @discardableResult
    public override func visitProgram(_ program: AST.Program, additional: Any? = nil) -> Any? {
        super.visitProgram(program, additional: additional)
    }

    @discardableResult
    public override func visitTypeAliasDecl(_ typeAliasDecl: AST.TypeAliasDecl, additional: Any? = nil) -> Any? {
        let symbol = typeAliasDecl.symbol!
        if state == .CollectingTypealias {
            typealiasDecls[symbol.id] = typeAliasDecl
        }
        symbol.targetType = evaluate(typeAliasDecl.typeExpression)
        return nil
    }

    @discardableResult
    public override func visitFunctionDecl(_ functionDecl: AST.FunctionDecl, additional: Any? = nil) -> Any? {
        guard state == .Checking else {
            return nil
        }
        let symbol = functionDecl.symbol!
        withScope(symbol.scope) {
            let parameterTypes = evaluateParameterTypes(functionDecl.parameters, in: symbol)
            let returnType = if let returnTypeExpression = functionDecl.returnTypeExpression {
                evaluate(returnTypeExpression)
            } else {
                TrussType.VoidType.INSTANCE
            }
            let functionType = functionType(
                labels: functionDecl.parameters.map { $0.label?.value },
                parameterTypes: parameterTypes,
                isVariadic: functionDecl.varargToken != nil,
                asyncToken: functionDecl.asyncToken,
                throwsClause: functionDecl.throwsClause,
                returnType: returnType
            )
            symbol.functionType = functionType
            functionReturnTypes.append(returnType)
            switch functionDecl.body {
            case let .Block(statements):
                for statement in statements {
                    visit(statement)
                }
                if !(returnType is TrussType.VoidType), let last = statements.last as? AST.ExpressionStatement {
                    check(last.expression, returnType)
                }
            case let .Expression(expression):
                if returnType is TrussType.VoidType {
                    solve(expression)
                } else {
                    check(expression, returnType)
                }
            default:
                break
            }
            functionReturnTypes.removeLast()
        }
        return nil
    }

    @discardableResult
    public override func visitVariableDecl(_ variableDecl: AST.VariableDecl, additional: Any? = nil) -> Any? {
        guard state == .Checking else {
            return nil
        }
        let symbol = variableDecl.symbol!
        if let typeExpression = variableDecl.typeExpression {
            let ty = evaluate(typeExpression)
            symbol.type = ty
            if let initializer = variableDecl.initializer {
                let freshTy = freshTypeVariable()
                initializer.ty = freshTy
                solve(initializer, constraints: [.ConvertibleTo(freshTy, ty)])
            }
        } else if let initializer = variableDecl.initializer {
            solve(initializer)
            symbol.type = initializer.ty
        } else {
            // TODO: emit error
        }
        return nil
    }

    @discardableResult
    public override func visitReturn(_ returnStatement: AST.Return, additional: Any? = nil) -> Any? {
        if let value = returnStatement.value {
            if let expected = functionReturnTypes.last {
                check(value, expected)
            } else {
                solve(value)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitWhile(_ whileStatement: AST.While, additional: Any? = nil) -> Any? {
        check(whileStatement.condition, stdType("Bool")!)
        for statement in whileStatement.body {
            visit(statement, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitRepeatWhile(_ repeatWhile: AST.RepeatWhile, additional: Any? = nil) -> Any? {
        for statement in repeatWhile.body {
            visit(statement, additional: additional)
        }
        check(repeatWhile.condition, stdType("Bool")!)
        return nil
    }

    @discardableResult
    public override func visitExpressionStatement(
        _ expressionStatement: AST.ExpressionStatement,
        additional: Any? = nil
    ) -> Any? {
        solve(expressionStatement.expression)
        return nil
    }

    private func solve(_ expression: AST.Expression, constraints: [Constraint]? = nil) {
        var constraints: [Constraint] = constraints ?? []
        generateConstraints(expression, &constraints)
        print(constraints)
        solveConstraints(constraints)
    }

    private func generateConstraints(_ expression: AST.Expression, _ constraints: inout [Constraint]) {
        let ty = expression.ty ?? {
            let t = freshTypeVariable()
            expression.ty = t
            return t
        }()
        switch expression {
        case is AST.IntegerLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByIntegerLiteral")!))
        case is AST.FloatLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByFloatLiteral")!))
        case is AST.CharLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByCharLiteral")!))
        case is AST.BoolLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByBoolLiteral")!))
        case is AST.NullLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByNullLiteral")!))
        case is AST.NullptrLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByNullptrLiteral")!))
        case is AST.VoidLiteral:
            constraints.append(.ConformsTo(ty, stdType("ExpressibleByVoidLiteral")!))
        case let parenthetical as AST.Parenthetical:
            parenthetical.ty = ty
            generateConstraints(parenthetical.inner, &constraints)
        case let ifExpr as AST.If:
            constrain(ifExpr.condition, to: stdType("Bool")!, &constraints)
            if let elseKind = ifExpr.elseKind {
                generateConstraints(for: ifExpr.then, ty, &constraints)
                switch elseKind {
                case let .Block(statements):
                    generateConstraints(for: statements, ty, &constraints)
                case let .If(innerIf):
                    constrain(innerIf, to: ty, &constraints)
                    generateConstraints(innerIf, &constraints)
                }
            } else {
                for statement in ifExpr.then {
                    visit(statement)
                }
            }
        case let selfExpression as AST.SelfExpression:
            constraints.append(.Equals(ty, selfExpression.symbol!.type!))
        case let superExpression as AST.SuperExpression:
            if let classType = superExpression.symbol?.type as? TrussType.ClassType,
               let superclass = classType.superclass
            {
                constraints.append(.Equals(ty, superclass))
            } else {
                // TODO: emit error
            }
        case let dereference as AST.Dereference:
            dereference.expression.ty = TrussType.PointerType(ty)
            generateConstraints(dereference.expression, &constraints)
        case let addressOf as AST.AddressOf:
            let freshTy = freshTypeVariable()
            addressOf.expression.ty = freshTy
            generateConstraints(addressOf.expression, &constraints)
            constraints.append(.Equals(ty, TrussType.PointerType(freshTy, isNonnull: true)))
        case let sizeofExpression as AST.SizeofExpression:
            let type = evaluate(sizeofExpression.type)
            sizeofExpression.typeType = type
            if type is TrussType.ProtocolType {
                context.emitError(
                    "cannot determine size of protocol type '\(type.text)'",
                    at: sizeofExpression.token
                )
            }
            constraints.append(.Equals(ty, stdType("UInt64")!))
        default:
            break
        }
    }

    private func generateConstraints(
        for statements: [AST.Statement],
        _ ty: TrussType.TrussType,
        _ constraints: inout [Constraint]
    ) {
        for i in 0 ..< (statements.count - 1) {
            visit(statements[i])
        }
        if let last = statements.last {
            if let expressionStatement = last as? AST.ExpressionStatement {
                constrain(expressionStatement.expression, to: ty, &constraints)
                generateConstraints(expressionStatement.expression, &constraints)
            } else {
                visit(last)
            }
        }
    }

    private func solveConstraints(_ constraints: [Constraint]) -> Bool {
        // TODO:
        false
    }

    private func constrain(
        _ expression: AST.Expression,
        to expected: TrussType.TrussType,
        _ constraints: inout [Constraint]
    ) {
        let ty = expression.ty ?? {
            let t = freshTypeVariable()
            expression.ty = t
            return t
        }()
        constraints.append(.ConvertibleTo(ty, expected))
    }

    private func freshTypeVariable(_ name: String? = nil) -> TrussType.TypeVariableType {
        let variable = TrussType.TypeVariableType(Id.TypeVariableId(nextTypeVariableId), name)
        nextTypeVariableId += 1
        return variable
    }

    private func evaluateParameterTypes(
        _ parameters: [AST.FunctionDecl.Parameter],
        in symbol: Symbol.FunctionSymbol
    ) -> [TrussType.TrussType] {
        var types: [TrussType.TrussType] = []
        for parameter in parameters {
            let type: TrussType.TrussType =
                if let ty = parameter.typeExpression {
                    evaluate(ty)
                } else {
                    TrussType.ErrorType.INSTANCE
                }
            let variable = symbol.scope.values[parameter.name.value]!.first as! Symbol.VariableSymbol
            variable.type = type
            types.append(type)
            if let defaultValue = parameter.defaultValue {
                check(defaultValue, type)
            }
        }
        return types
    }

    private func evaluate(_ expression: AST.Expression) -> TrussType.TrussType {
        let result: TrussType.TrussType
        switch expression {
        case let variable as AST.Variable:
            if let symbol = variable.symbol {
                result = evaluateSymbol(symbol)
            } else {
                context.emitError("cannot find type '\(variable.name.value)'", at: variable.name)
                result = TrussType.ErrorType.INSTANCE
            }
        case let member as AST.MemberAccess:
            if let symbol = member.symbol {
                result = evaluateSymbol(symbol)
            } else {
                context.emitError("cannot find type '\(member.member.value)'", at: member.member)
                result = TrussType.ErrorType.INSTANCE
            }
        case let implicit as AST.ImplicitMemberAccess:
            if let symbol = implicit.symbol {
                result = evaluateSymbol(symbol)
            } else {
                context.emitError("cannot find type '\(implicit.name.value)'", at: implicit.name)
                result = TrussType.ErrorType.INSTANCE
            }
        case let parenthetical as AST.Parenthetical:
            result = evaluate(parenthetical.inner)
        case let pointerType as AST.PointerType:
            let pointee = evaluate(pointerType.wrappedType)
            result = pointee is TrussType.ErrorType ? TrussType.ErrorType.INSTANCE : TrussType.PointerType(
                pointee,
                isNonnull: pointerType.isNonnull
            )
        case is AST.VoidLiteral:
            result = TrussType.VoidType.INSTANCE
        default:
            result = TrussType.ErrorType.INSTANCE
        }
        expression.ty = result
        return result
    }

    private func evaluateSymbol(_ symbol: Symbol.Symbol) -> TrussType.TrussType {
        switch symbol {
        case let nominal as Symbol.NominalTypeSymbol:
            return context.typeTable[nominal.typeId!]!
        case let typeAlias as Symbol.TypeAliasSymbol:
            if let target = typeAlias.targetType {
                return target
            }
            if resolvingTypealiases.contains(symbol.id) {
                context.emitError(
                    "circular reference to typealias '\(symbol.name)'", at: symbol.sourceToken!
                )
                return TrussType.ErrorType.INSTANCE
            }
            guard let decl = typealiasDecls[symbol.id] else {
                return TrussType.ErrorType.INSTANCE
            }
            resolvingTypealiases.insert(symbol.id)
            defer {
                resolvingTypealiases.remove(symbol.id)
            }
            typeAlias.targetType = evaluate(decl.typeExpression)
            return typeAlias.targetType ?? TrussType.ErrorType.INSTANCE
        case let builtin as Symbol.BuiltinTypeSymbol:
            return switch builtin.name {
            case "Void":
                TrussType.VoidType.INSTANCE
            case "Never":
                TrussType.NeverType.INSTANCE
            default:
                TrussType.BuiltinType(builtin.name)
            }
        default:
            fatalError()
        }
    }

    private func check(_ expression: AST.Expression, _ expected: TrussType.TrussType) {
        let freshTy = freshTypeVariable()
        expression.ty = freshTy
        solve(expression, constraints: [.ConvertibleTo(freshTy, expected)])
    }

    private func builtinPrimitiveKind(of type: TrussType.TrussType) -> TIRType.PrimitiveKind? {
        guard let builtin = type as? TrussType.BuiltinType,
              let info = Builtin.typeInfos.first(where: { $0.name == builtin.name })
        else {
            return nil
        }
        return info.kind
    }

    private func functionType(
        selfType: TrussType.TrussType? = nil,
        labels: [String?],
        parameterTypes: [TrussType.TrussType],
        isVariadic: Bool,
        asyncToken: Token?,
        throwsClause: AST.ThrowsClause?,
        returnType: TrussType.TrussType
    ) -> TrussType.FunctionType {
        TrussType.FunctionType(
            selfType: selfType,
            parameters: zip(labels, parameterTypes).map { label, type in
                TrussType.FunctionType.Parameter(label: label, type: type)
            },
            isVariadic: isVariadic,
            isAsync: asyncToken != nil,
            isThrowing: throwsClause != nil,
            throwsTypes: (throwsClause?.types ?? []).map(evaluate),
            returnType: returnType
        )
    }

    private func stdType(_ name: String) -> TrussType.TrussType? {
        if let cached = stdTypeCache[name] {
            cached
        } else if let package = context.name2Package["Truss"],
                  let symbol = package.scope.types[name]
        {
            evaluateSymbol(symbol)
        } else if let package = context.name2Package[Builtin.packageName],
                  let symbol = package.scope.types[name]
        {
            evaluateSymbol(symbol)
        } else {
            nil
        }
    }

    private func symbolType(of symbol: Symbol.Symbol) -> TrussType.TrussType {
        switch symbol {
        case let variable as Symbol.VariableSymbol:
            variable.type!
        default:
            TrussType.ErrorType.INSTANCE
        }
    }

    private func withScope(_ scope: Scope?, _ body: () -> Void) {
        guard let scope else {
            body()
            return
        }
        scopeStack.append(scope)
        body()
        scopeStack.removeLast()
    }

    public static func resolvedFunctionSymbol(of expression: AST.Expression) -> Symbol.FunctionSymbol? {
        if let variable = expression as? AST.Variable {
            return variable.symbol as? Symbol.FunctionSymbol
        }
        if let member = expression as? AST.MemberAccess {
            return member.symbol as? Symbol.FunctionSymbol
        }
        if let implicit = expression as? AST.ImplicitMemberAccess {
            return implicit.symbol as? Symbol.FunctionSymbol
        }
        if let generic = expression as? AST.GenericApplication {
            return resolvedFunctionSymbol(of: generic.base)
        }
        return nil
    }

    public static func resolvedFunctionSymbols(of expression: AST.Expression) -> [Symbol.FunctionSymbol] {
        if let variable = expression as? AST.Variable {
            return variable.overloads ?? []
        }
        if let member = expression as? AST.MemberAccess {
            return member.overloads ?? []
        }
        if let implicit = expression as? AST.ImplicitMemberAccess {
            return implicit.overloads ?? []
        }
        if let generic = expression as? AST.GenericApplication {
            return resolvedFunctionSymbols(of: generic.base)
        }
        return []
    }
}

public enum Constraint: CustomStringConvertible {
    case Equals(TrussType.TrussType, TrussType.TrussType)
    case ConvertibleTo(TrussType.TrussType, TrussType.TrussType)
    case ConformsTo(TrussType.TrussType, TrussType.TrussType)
    case Disjunction(TrussType.TrussType, [OverloadChoice])

    public var description: String {
        switch self {
        case let .Equals(t1, t2):
            ".Equals(\(t1.text), \(t2.text))"
        case let .ConvertibleTo(t1, t2):
            ".ConvertibleTo(\(t1.text), \(t2.text))"
        case let .ConformsTo(t1, t2):
            ".ConformsTo(\(t1.text), \(t2.text))"
        case let .Disjunction(t, choices):
            ".Disjunction(\(t.text), \(choices))"
        }
    }
}

public struct OverloadChoice: CustomStringConvertible {
    public let ty: TrussType.TrussType

    public var description: String {
        "OverloadChoice(\(ty.text))"
    }
}
