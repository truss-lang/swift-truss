import SwiftBetterDiagnostic
import TrussCore

public final class AccessChecker: AST.Visitor {
    private let context: Context
    private var initDepth = 0
    private var typeStack: [Symbol.NominalTypeSymbol] = []
    private var scopeStack: [Scope] = []
    private var currentPackageSymbol: Symbol.PackageSymbol? = nil
    private var currentModuleSymbol: Symbol.ModuleSymbol? = nil

    public init(context: Context) {
        self.context = context
    }

    @discardableResult
    public override func visitProgram(_ program: AST.Program, additional: Any? = nil) -> Any? {
        let packageSymbol = program.packageSymbol!
        let lastPackage = currentPackageSymbol
        let lastModule = currentModuleSymbol
        currentPackageSymbol = packageSymbol
        currentModuleSymbol = nil
        scopeStack.append(packageSymbol.scope)
        super.visitProgram(program, additional: additional)
        scopeStack.removeLast()
        currentPackageSymbol = lastPackage
        currentModuleSymbol = lastModule
        return nil
    }

    @discardableResult
    public override func visitModuleDecl(_ moduleDecl: AST.ModuleDecl, additional: Any? = nil) -> Any? {
        let moduleSymbol = moduleDecl.symbol!
        let lastModule = currentModuleSymbol
        currentModuleSymbol = moduleSymbol
        scopeStack.append(moduleSymbol.scope)
        super.visitModuleDecl(moduleDecl, additional: additional)
        scopeStack.removeLast()
        currentModuleSymbol = lastModule
        return nil
    }

    @discardableResult
    public override func visitExtensionDecl(
        _ extensionDecl: AST.ExtensionDecl, additional: Any? = nil
    ) -> Any? {
        let virtualScope = extensionDecl.virtualScope!
        if let base = resolveTypeSymbol(extensionDecl.base) as? Symbol.NominalTypeSymbol {
            typeStack.append(base)
            scopeStack.append(virtualScope)
            for statement in extensionDecl.body {
                visit(statement, additional: additional)
            }
            scopeStack.removeLast()
            typeStack.removeLast()
        } else {
            scopeStack.append(virtualScope)
            for statement in extensionDecl.body {
                visit(statement, additional: additional)
            }
            scopeStack.removeLast()
        }
        return nil
    }

    @discardableResult
    public override func visitStructDecl(_ structDecl: AST.StructDecl, additional: Any? = nil) -> Any? {
        withType(structDecl.symbol) {
            super.visitStructDecl(structDecl, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitClassDecl(_ classDecl: AST.ClassDecl, additional: Any? = nil) -> Any? {
        let symbol = classDecl.symbol as? Symbol.ClassSymbol
        if let symbol, let superclass = symbol.superclass {
            checkAccess(of: superclass, at: classDecl.name)
            if superclass.isFinal {
                context.emitError(
                    "cannot inherit from final class '\(superclass.name)'",
                    at: classDecl.name
                )
            }
            if !superclass.access.isAtLeast(symbol.access) {
                context.emitError(
                    "'\(symbol.name)' must be declared \(superclass.access.sourceText) because its superclass '\(superclass.name)' is \(superclass.access.sourceText)",
                    at: classDecl.name
                )
            }
        }
        withType(symbol) {
            super.visitClassDecl(classDecl, additional: additional)
            if let symbol {
                checkAbstractImplementations(of: symbol, at: classDecl.name)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitEnumDecl(_ enumDecl: AST.EnumDecl, additional: Any? = nil) -> Any? {
        withType(enumDecl.symbol) {
            super.visitEnumDecl(enumDecl, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitProtocolDecl(
        _ protocolDecl: AST.ProtocolDecl, additional: Any? = nil
    ) -> Any? {
        withType(protocolDecl.symbol) {
            super.visitProtocolDecl(protocolDecl, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitActorDecl(_ actorDecl: AST.ActorDecl, additional: Any? = nil) -> Any? {
        withType(actorDecl.symbol) {
            super.visitActorDecl(actorDecl, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitMemberAccess(
        _ memberAccess: AST.MemberAccess, additional: Any? = nil
    ) -> Any? {
        visit(memberAccess.object, additional: additional)
        if let symbol = memberAccess.symbol ?? memberSymbol(of: memberAccess) {
            checkAccess(of: symbol, at: memberAccess.member)
        }
        return nil
    }

    @discardableResult
    public override func visitImplicitMemberAccess(
        _ implicitMemberAccess: AST.ImplicitMemberAccess, additional: Any? = nil
    ) -> Any? {
        if let symbol = implicitMemberAccess.symbol {
            checkAccess(of: symbol, at: implicitMemberAccess.name)
        }
        return nil
    }

    @discardableResult
    public override func visitSubscript(
        _ subscriptExpression: AST.Subscript, additional: Any? = nil
    ) -> Any? {
        visit(subscriptExpression.base, additional: additional)
        for argument in subscriptExpression.arguments {
            visit(argument.value, additional: additional)
        }
        if let overloads = subscriptExpression.overloads, !overloads.isEmpty,
           let token = tokenOf(subscriptExpression.base)
        {
            let anyVisible = overloads.contains {
                isVisible($0, at: token, using: $0.access)
            }
            if !anyVisible, let first = overloads.first {
                checkAccess(of: first, at: token)
            }
        }
        return nil
    }

    @discardableResult
    public override func visitVariable(_ variable: AST.Variable, additional: Any? = nil) -> Any? {
        if let symbol = variable.symbol,
           !(symbol is Symbol.ModuleSymbol),
           !(symbol is Symbol.PackageSymbol)
        {
            checkAccess(of: symbol, at: variable.name)
        }
        return nil
    }

    @discardableResult
    public override func visitCall(_ call: AST.Call, additional: Any? = nil) -> Any? {
        visit(call.callee, additional: additional)
        for argument in call.arguments {
            visit(argument.value, additional: additional)
        }
        for (_, closure) in call.trailingClosures {
            visit(closure, additional: additional)
        }
        if let symbol = AST.Expression.resolvedFunctionSymbol(of: call.callee),
           let token = tokenOf(call)
        {
            checkAccess(of: symbol, at: token)
        }
        if let variable = call.callee as? AST.Variable,
           let symbol = variable.symbol as? Symbol.ClassSymbol,
           symbol.isAbstract
        {
            context.emitError(
                "cannot instantiate abstract class '\(symbol.name)'", at: variable.name
            )
        }
        return nil
    }

    @discardableResult
    public override func visitBinary(_ binary: AST.Binary, additional: Any? = nil) -> Any? {
        visit(binary.left, additional: additional)
        visit(binary.right, additional: additional)
        if binary.isAssignment {
            checkWriteAccess(of: binary.left)
        }
        return nil
    }

    @discardableResult
    public override func visitFunctionDecl(
        _ functionDecl: AST.FunctionDecl, additional: Any? = nil
    ) -> Any? {
        if let symbol = functionDecl.symbol {
            checkOverride(
                of: symbol,
                hasOverrideModifier: functionDecl.modifiers.contains { $0.kind == .Override },
                at: functionDecl.name
            )
            checkDeclarationAccess(
                of: symbol,
                typeExpressions: functionDecl.parameters.map(\.typeExpression),
                returnExpression: functionDecl.returnTypeExpression,
                what: "method", name: functionDecl.name
            )
        }
        withFunctionScope(functionDecl.symbol) {
            super.visitFunctionDecl(functionDecl, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitInitDecl(_ initDecl: AST.InitDecl, additional: Any? = nil) -> Any? {
        if let symbol = initDecl.symbol {
            checkOverride(
                of: symbol,
                hasOverrideModifier: initDecl.modifiers.contains { $0.kind == .Override },
                at: initDecl.token
            )
            checkDeclarationAccess(
                of: symbol,
                typeExpressions: initDecl.parameters.map(\.typeExpression),
                returnExpression: nil,
                what: "initializer", name: initDecl.token
            )
        }
        withFunctionScope(initDecl.symbol) {
            initDepth += 1
            super.visitInitDecl(initDecl, additional: additional)
            initDepth -= 1
        }
        return nil
    }

    @discardableResult
    public override func visitSubscriptDecl(
        _ subscriptDecl: AST.SubscriptDecl, additional: Any? = nil
    ) -> Any? {
        if let symbol = subscriptDecl.symbol {
            checkOverride(
                of: symbol,
                hasOverrideModifier: subscriptDecl.modifiers.contains { $0.kind == .Override },
                at: subscriptDecl.token
            )
            checkDeclarationAccess(
                of: symbol,
                typeExpressions: subscriptDecl.parameters.map(\.typeExpression),
                returnExpression: subscriptDecl.returnType,
                what: "subscript", name: subscriptDecl.token
            )
        }
        return super.visitSubscriptDecl(subscriptDecl, additional: additional)
    }

    @discardableResult
    public override func visitVariableDecl(
        _ variableDecl: AST.VariableDecl, additional: Any? = nil
    ) -> Any? {
        if let symbol = variableDecl.symbol {
            checkOverride(
                of: symbol,
                hasOverrideModifier: variableDecl.modifiers.contains { $0.kind == .Override },
                at: variableDecl.name
            )
            checkDeclarationAccess(
                of: symbol,
                typeExpressions: [variableDecl.typeExpression],
                returnExpression: nil,
                what: "property", name: variableDecl.name
            )
        }
        super.visitVariableDecl(variableDecl, additional: additional)
        return nil
    }

    @discardableResult
    public override func visitAccessor(_ accessor: AST.Accessor, additional: Any? = nil) -> Any? {
        withFunctionScope(accessor.symbol) {
            super.visitAccessor(accessor, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitTypeAliasDecl(
        _ typeAliasDecl: AST.TypeAliasDecl, additional: Any? = nil
    ) -> Any? {
        if let symbol = typeAliasDecl.symbol {
            checkDeclarationAccess(
                of: symbol,
                typeExpressions: [typeAliasDecl.typeExpression],
                returnExpression: nil,
                what: "typealias", name: typeAliasDecl.name
            )
        }
        super.visitTypeAliasDecl(typeAliasDecl, additional: additional)
        return nil
    }

    private func isVisible(_ symbol: Symbol.Symbol, at token: Token, using level: AccessLevel) -> Bool {
        switch level {
        case .Open, .Public:
            return true
        case .Internal:
            if let symbolModule = symbol.moduleSymbol, let currentModule = currentModuleSymbol {
                return symbolModule === currentModule
            }
            return symbol.moduleSymbol == nil && currentModuleSymbol == nil
        case .PackagePrivate:
            return symbol.packageId == currentPackageSymbol?.id
        case .FilePrivate:
            return symbol.sourceToken?.id == token.id
        case .Private:
            return isPrivateVisible(symbol, at: token)
        case .Protected:
            return isProtectedVisible(symbol)
        }
    }

    private func isPrivateVisible(_ symbol: Symbol.Symbol, at token: Token) -> Bool {
        guard symbol.sourceToken?.id == token.id else {
            return false
        }
        guard let memberOf = symbol.memberOf else {
            return true
        }
        return typeStack.last?.id == memberOf
    }

    private func isProtectedVisible(_ symbol: Symbol.Symbol) -> Bool {
        guard let memberOf = symbol.memberOf,
              let declaring = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
              let accessPoint = typeStack.last
        else {
            return false
        }
        var current: Symbol.NominalTypeSymbol? = accessPoint
        while let c = current {
            if c.id == declaring.id {
                return true
            }
            current = (c as? Symbol.ClassSymbol)?.superclass
        }
        return false
    }

    private func withType(_ type: Symbol.NominalTypeSymbol?, body: () -> Void) {
        guard let type else {
            return
        }
        typeStack.append(type)
        scopeStack.append(type.scope)
        body()
        scopeStack.removeLast()
        typeStack.removeLast()
    }

    private func withFunctionScope(
        _ symbol: Symbol.FunctionSymbol?, body: () -> Void
    ) {
        guard let symbol else {
            return
        }
        scopeStack.append(symbol.scope)
        body()
        scopeStack.removeLast()
    }

    private func checkAccess(of symbol: Symbol.Symbol, at token: Token) {
        if !isVisible(symbol, at: token, using: symbol.access) {
            context.emitError(
                "'\(symbol.name)' is \(symbol.access.sourceText)", at: token,
                notes: declarationNotes(of: symbol)
            )
        }
    }

    private func checkSetter(of symbol: Symbol.Symbol, at token: Token) {
        let setter = symbol.setterAccess ?? symbol.access
        if !isVisible(symbol, at: token, using: setter) {
            context.emitError(
                "cannot assign to '\(symbol.name)': its setter is \(setter.sourceText)",
                at: token,
                notes: declarationNotes(of: symbol)
            )
        }
    }

    private func checkMutable(of symbol: Symbol.Symbol, at token: Token) {
        if let variable = symbol as? Symbol.VariableSymbol, !variable.isMutable {
            context.emitError(
                "cannot assign to immutable variable '\(symbol.name)'", at: token
            )
        }
    }

    private func rootVariable(of expression: AST.Expression) -> Symbol.VariableSymbol? {
        switch expression {
        case let variable as AST.Variable:
            variable.symbol as? Symbol.VariableSymbol
        case let member as AST.MemberAccess:
            rootVariable(of: member.object)
        case let subscriptExpression as AST.Subscript:
            rootVariable(of: subscriptExpression.base)
        case let parenthetical as AST.Parenthetical:
            rootVariable(of: parenthetical.inner)
        default:
            nil
        }
    }

    private func checkWriteAccess(of target: AST.Expression) {
        switch target {
        case let variable as AST.Variable:
            if let symbol = variable.symbol {
                checkMutable(of: symbol, at: variable.name)
                checkSetter(of: symbol, at: variable.name)
            }
        case let member as AST.MemberAccess:
            if let root = rootVariable(of: member), !root.hasMutableContents {
                context.emitError(
                    "cannot assign to property '\(member.member.value)' on immutable value '\(root.name)'",
                    at: member.member
                )
            } else if let symbol = member.symbol ?? memberSymbol(of: member) {
                let isSelfMemberInInit = initDepth > 0 && member.object is AST.SelfExpression
                if !isSelfMemberInInit {
                    checkMutable(of: symbol, at: member.member)
                }
                checkSetter(of: symbol, at: member.member)
            }
        case let subscriptExpression as AST.Subscript:
            if let root = rootVariable(of: subscriptExpression), !root.hasMutableContents {
                context.emitError(
                    "cannot assign to subscript on immutable value '\(root.name)'",
                    at: subscriptExpression.sourceRange
                )
            } else if let base = subscriptExpression.base as? AST.Variable,
                      let symbol = base.symbol as? Symbol.VariableSymbol, !symbol.isMutable
            {
                context.emitError(
                    "cannot assign to immutable variable '\(symbol.name)'",
                    at: subscriptExpression.sourceRange
                )
            }
        default:
            break
        }
    }

    private func checkDeclarationAccess(
        of symbol: Symbol.Symbol, typeExpressions: [AST.Expression?],
        returnExpression: AST.Expression?, what: String, name: Token
    ) {
        for typeExpression in typeExpressions {
            if let typeExpression, let typeSymbol = resolveTypeSymbol(typeExpression) {
                checkTypeUse(typeSymbol, in: symbol, at: name, what: what, name: name, detail: "parameter")
            }
        }
        if let returnExpression, let typeSymbol = resolveTypeSymbol(returnExpression) {
            checkTypeUse(typeSymbol, in: symbol, at: name, what: what, name: name, detail: "return type")
        }
    }

    private func checkTypeUse(
        _ typeSymbol: Symbol.Symbol, in declSymbol: Symbol.Symbol, at token: Token,
        what: String, name: Token, detail: String
    ) {
        guard typeSymbol is Symbol.NominalTypeSymbol || typeSymbol is Symbol.TypeAliasSymbol else {
            return
        }
        checkAccess(of: typeSymbol, at: token)
        if !typeSymbol.access.isAtLeast(declSymbol.access) {
            context.emitError(
                "\(what) '\(name.value)' must be declared \(typeSymbol.access.sourceText) because its \(detail) uses a \(typeSymbol.access.sourceText) type '\(typeSymbol.name)'",
                at: token
            )
        }
    }

    private func checkOverride(
        of symbol: Symbol.Symbol, hasOverrideModifier: Bool, at token: Token
    ) {
        guard let enclosing = typeStack.last as? Symbol.ClassSymbol else {
            return
        }
        guard let target = findOverrideTarget(symbol.name, from: enclosing.superclass) else {
            if hasOverrideModifier {
                context.emitError(
                    "method '\(symbol.name)' does not override any method from its superclass",
                    at: token
                )
            }
            return
        }
        if hasOverrideModifier {
            if target.isFinal {
                context.emitError(
                    "cannot override final member '\(target.name)'", at: token
                )
            } else if !target.isAbstract, target.access != .Open, target.access != .Protected {
                context.emitError(
                    "cannot override non-open member '\(target.name)'", at: token
                )
            }
        } else if target.access == .Open || target.access == .Protected || target.isAbstract {
            context.emitError(
                "overriding declaration requires an 'override' keyword", at: token
            )
        }
    }

    private func findOverrideTarget(
        _ name: String, from superclass: Symbol.ClassSymbol?
    ) -> Symbol.Symbol? {
        var current = superclass
        while let c = current {
            if let symbol = c.scope.values[name]?.first(where: {
                $0.access != .Private && $0.access != .FilePrivate
            }) {
                return symbol
            }
            current = c.superclass
        }
        return nil
    }

    private func checkAbstractImplementations(of classSymbol: Symbol.ClassSymbol, at token: Token) {
        guard !classSymbol.isAbstract else {
            return
        }
        var missing: [Symbol.FunctionSymbol] = []
        var current = classSymbol.superclass
        while let c = current {
            for symbol in c.scope.values.values.flatMap({ $0 }) {
                if let function = symbol as? Symbol.FunctionSymbol,
                   function.isAbstract,
                   !hasImplementation(of: function, in: classSymbol)
                {
                    missing.append(function)
                }
            }
            current = c.superclass
        }
        for function in missing {
            context.emitError(
                "missing implementation of abstract member '\(function.name)'", at: token
            )
        }
    }

    private func hasImplementation(
        of abstract: Symbol.FunctionSymbol, in classSymbol: Symbol.ClassSymbol
    ) -> Bool {
        var current: Symbol.NominalTypeSymbol? = classSymbol
        while let c = current {
            let symbols = c.scope.values[abstract.name] ?? []
            if symbols.contains(where: { symbol in
                if let function = symbol as? Symbol.FunctionSymbol {
                    return !function.isAbstract
                }
                return true
            }) {
                return true
            }
            current = (c as? Symbol.ClassSymbol)?.superclass
        }
        return false
    }

    private func declarationNotes(of symbol: Symbol.Symbol) -> [Diagnostic] {
        guard let sourceToken = symbol.sourceToken,
              let source = context.sourceTable[sourceToken.id]
        else {
            return []
        }
        return [
            Diagnostic(
                severity: .note, message: "declared here",
                range: sourceToken.sourceRange(in: source.stringSourceBuffer)
            ),
        ]
    }

    private func tokenOf(_ expression: AST.Expression) -> Token? {
        switch expression {
        case let variable as AST.Variable:
            variable.name
        case let member as AST.MemberAccess:
            member.member
        case let call as AST.Call:
            tokenOf(call.callee)
        case let subscriptExpression as AST.Subscript:
            tokenOf(subscriptExpression.base)
        default:
            nil
        }
    }

    private func memberSymbol(of memberAccess: AST.MemberAccess) -> Symbol.Symbol? {
        guard let declaring = staticTypeSymbol(of: memberAccess.object) else {
            return nil
        }
        return declaring.scope.values[memberAccess.member.value]?.first
    }

    private func staticTypeSymbol(of expression: AST.Expression) -> Symbol.NominalTypeSymbol? {
        guard let ty = expression.ty else {
            return nil
        }
        let nominal: TrussType.NominalType? =
            ty as? TrussType.NominalType
                ?? (ty as? TrussType.GenericInstantiation).flatMap {
                    if let base = $0.base as? TrussType.NominalType, base.name == "Optional" {
                        $0.arguments.first
                    } else {
                        nil
                    }
                } as? TrussType.NominalType
                ?? (ty as? TrussType.GenericInstantiation)?.base as? TrussType.NominalType
        guard let nominal else {
            return nil
        }
        for symbol in context.id2Symbol.values {
            if let nominalSymbol = symbol as? Symbol.NominalTypeSymbol,
               nominalSymbol.typeId == nominal.id
            {
                return nominalSymbol
            }
        }
        return nil
    }

    private func resolveTypeSymbol(_ expression: AST.Expression) -> Symbol.Symbol? {
        switch expression {
        case let variable as AST.Variable:
            return lookupType(variable.name.value)
        case let member as AST.MemberAccess:
            guard let object = resolveTypeSymbol(member.object) else {
                return nil
            }
            let scope = (object as? Symbol.NominalTypeSymbol)?.scope
                ?? (object as? Symbol.ModuleSymbol)?.scope
            return scope?.types[member.member.value]
        case let generic as AST.GenericApplication:
            return resolveTypeSymbol(generic.base)
        case let sequential as AST.Sequential:
            guard
                sequential.genericApplicationGroupCloseIndex() != nil,
                let base = sequential.operands.first
            else {
                return nil
            }
            return resolveTypeSymbol(base)
        case let optional as AST.OptionalType:
            return resolveTypeSymbol(optional.wrappedType)
        case let variadic as AST.VariadicType:
            return resolveTypeSymbol(variadic.base)
        default:
            return nil
        }
    }

    private func lookupType(_ name: String) -> Symbol.Symbol? {
        for scope in scopeStack.reversed() {
            if let symbol = scope.types[name] {
                return symbol
            }
            if let symbol = scope.modules[name] {
                return symbol
            }
        }
        return nil
    }
}
