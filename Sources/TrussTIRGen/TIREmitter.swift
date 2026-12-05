import SwiftBetterDiagnostic
import TrussCore

public final class TIREmitter: AST.Visitor {
    private struct BuiltinArith {
        let op: TIR.ArithOp
        let arity: Int
    }

    private class LabelTarget {
        let block: TIR.BasicBlock
        init(block: TIR.BasicBlock) {
            self.block = block
        }
    }

    private class LoopTarget {
        var condBlock: TIR.BasicBlock?
        var nextBlock: TIR.BasicBlock?
        init() {}
    }

    private class DeferDomain {
        var defers: [AST.Defer] = []
        init() {}
    }

    private let context: Context
    private let gen: GenerationContext
    private var currentFunction: TIR.Function?
    private var variableMap: [ObjectIdentifier: [String: Int]] = [:]
    private var localVariableMap: [[String: TIR.Value]] = []
    private var labelMap: [String: LabelTarget] = [:]
    private var loopLabelMap: [ObjectIdentifier: [String]] = [:]
    private var loopTargetMap: [String: LoopTarget] = [:]
    private var loopTargetCache: [ObjectIdentifier: LoopTarget] = [:]
    private var loopStack: [LoopTarget] = []
    private var deferDomainStack: [DeferDomain] = []
    private var currentSourceRange: SourceRange = TIR.unknownSourceRange

    private var currentModule: TIR.Module? {
        get {
            gen.currentModule
        }
        set {
            gen.currentModule = newValue
        }
    }

    private var builder: TIR.Builder? {
        get { gen.builder }
        set { gen.builder = newValue }
    }

    init(context: Context, gen: GenerationContext) {
        self.context = context
        self.gen = gen
    }

    private func isKnown(_ range: SourceRange) -> Bool {
        range.start.buffer.filePath != TIR.unknownSourceRange.start.buffer.filePath
    }

    private func sourceRange(of token: Token) -> SourceRange? {
        guard let source = context.sourceTable[token.id] else {
            return nil
        }
        return token.sourceRange(in: source.stringSourceBuffer)
    }

    private var currentRange: SourceRange {
        if isKnown(currentSourceRange) {
            return currentSourceRange
        }
        if let currentFunction, isKnown(currentFunction.sourceRange) {
            return currentFunction.sourceRange
        }
        return currentSourceRange
    }

    @discardableResult
    private func at<T: TIR.Instruction>(_ instruction: T) -> T {
        instruction.sourceRange = currentRange
        return instruction
    }

    @discardableResult
    private func at<T: TIR.Value>(_ value: T) -> T {
        value.sourceRange = currentRange
        return value
    }

    @discardableResult
    public override func visit(_ node: AST.AstNode, additional: Any? = nil) -> Any? {
        guard let builder, let block = builder.insertPoint, block.function === currentFunction else {
            return super.visit(node, additional: additional)
        }
        let lastRange = currentSourceRange
        let startIndex = block.instructions.count
        currentSourceRange = node.sourceRange
        let result = super.visit(node, additional: additional)
        currentSourceRange = lastRange
        if builder.insertPoint === block {
            for index in startIndex ..< block.instructions.count {
                let instruction = block.instructions[index]
                guard !isKnown(instruction.sourceRange) else {
                    continue
                }
                instruction.sourceRange = node.sourceRange
            }
        }
        return result
    }

    private func visitExpression(_ expression: AST.Expression) -> TIR.Value {
        guard let v = visit(expression) as? TIR.Value else {
            fatalError("unreachable: an expression must lower to a TIR value")
        }
        guard expression.isLeftValue else {
            return v
        }
        if isAddressType(v.ty) || v is TIR.PropertyBinding || v is TIR.SubscriptBinding {
            return v
        }
        guard let builder else {
            fatalError("unreachable")
        }
        let tmp = builder.buildAllocStack(allocatedType: v.ty).result
        builder.buildStore(value: v, to: tmp)
        return tmp
    }

    @discardableResult
    public override func visitTypeAliasDecl(_: AST.TypeAliasDecl, additional _: Any? = nil) -> Any? {
        nil
    }

    @discardableResult
    public override func visitAssociatedTypeDecl(
        _: AST.AssociatedTypeDecl, additional _: Any? = nil
    ) -> Any? {
        nil
    }

    @discardableResult
    public override func visitEnumCaseDecl(_: AST.EnumCaseDecl, additional _: Any? = nil) -> Any? {
        // TODO:
        nil
    }

    @discardableResult
    public override func visitNominalTypeDecl(
        _ nominalTypeDecl: AST.NominalTypeDecl, additional: Any? = nil
    ) -> Any? {
        if let genericDecl = nominalTypeDecl.genericDecl {
            visitGenericDecl(genericDecl, additional: additional)
        }
        if let classDecl = nominalTypeDecl as? AST.ClassDecl,
           let symbol = classDecl.symbol,
           let defaultInitializer = gen.defaultInitializers[ObjectIdentifier(symbol)]
        {
            emitDefaultInitializer(defaultInitializer, owner: symbol)
        }
        for statement in nominalTypeDecl.body {
            visit(statement, additional: additional)
        }
        return nil
    }

    private func emitDefaultInitializer(
        _ function: TIR.Function, owner: Symbol.NominalTypeSymbol
    ) {
        emitFunctionBody(
            fn: function,
            parameters: [],
            parameterStartIndex: 1
        ) { [self] in
            emitDefaultFieldInitializers(of: owner, selfValue: getSelf())
            emitFunctionNormalExit()
        } prologue: { [self] in
            bindLocal("<self>", function.parameters[0])
        }
    }

    private func emitDefaultFieldInitializers(
        of owner: Symbol.NominalTypeSymbol, selfValue: TIR.Value
    ) {
        guard let builder,
              let typeId = owner.typeId,
              let properties = gen.storedProperties[typeId]
        else {
            return
        }
        for property in properties {
            guard let initializer = property.initializer else {
                continue
            }
            let value = visitExpression(initializer)
            let slot = propertyValue(
                of: property.symbol, obj: selfValue, sourceRange: initializer.sourceRange
            )
            at(builder.buildStore(value: value, to: slot))
        }
    }

    @discardableResult
    public override func visitFunctionDecl(_ functionDecl: AST.FunctionDecl, additional _: Any? = nil) -> Any? {
        guard let symbol = functionDecl.symbol,
              let fn = gen.functionsBySymbol[symbol.id]
        else {
            fatalError("unreachable")
        }
        fn.sourceRange = functionDecl.sourceRange
        guard let body = functionDecl.body else {
            return nil
        }
        let parameterStartIndex = if symbol.kind != .Function, symbol.kind != .StaticMethod {
            1
        } else {
            0
        }
        emitFunctionBody(
            fn: fn,
            parameters: functionDecl.parameters,
            parameterStartIndex: parameterStartIndex
        ) {
            switch body {
            case let .Block(statements):
                let v = visitBlock(statements)
                if let v {
                    emitReturn(v)
                } else {
                    emitFunctionNormalExit()
                }
            case let .Expression(expression):
                emitReturn(visitExpression(expression))
            }
        } prologue: { [self] in
            if symbol.kind != .Function, symbol.kind != .StaticMethod {
                bindLocal("<self>", fn.parameters[0])
            }
        }
        return nil
    }

    @discardableResult
    public override func visitInitDecl(_ initDecl: AST.InitDecl, additional _: Any? = nil) -> Any? {
        guard let body = initDecl.body,
              let symbol = initDecl.symbol,
              let fn = gen.functionsBySymbol[symbol.id]
        else {
            return nil
        }
        fn.sourceRange = initDecl.sourceRange
        emitFunctionBody(
            fn: fn,
            parameters: initDecl.parameters,
            parameterStartIndex: 1
        ) { [self] in
            if let memberOf = initDecl.symbol?.memberOf,
               let owner = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
            {
                emitDefaultFieldInitializers(of: owner, selfValue: getSelf())
            }
            visitStatements(body)
            emitFunctionNormalExit()
        } prologue: { [self] in
            bindLocal("<self>", fn.parameters[0])
        }
        return nil
    }

    @discardableResult
    public override func visitDeinitDecl(_ deinitDecl: AST.DeinitDecl, additional _: Any? = nil) -> Any? {
        guard let symbol = deinitDecl.symbol,
              let fn = gen.functionsBySymbol[symbol.id]
        else {
            fatalError("unreachable")
        }
        fn.sourceRange = deinitDecl.sourceRange
        emitFunctionBody(
            fn: fn,
            parameters: [],
            parameterStartIndex: 1
        ) {
            visitStatements(deinitDecl.body)
            emitFunctionNormalExit()
        } prologue: { [self] in
            bindLocal("<self>", fn.parameters[0])
        }
        return nil
    }

    @discardableResult
    public override func visitSubscriptDecl(_ subscriptDecl: AST.SubscriptDecl, additional: Any? = nil) -> Any? {
        for accessor in subscriptDecl.accessors {
            visit(accessor, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitAccessor(_ accessor: AST.Accessor, additional _: Any? = nil) -> Any? {
        guard let symbol = accessor.symbol,
              let fn = gen.functionsBySymbol[symbol.id]
        else {
            fatalError("unreachable")
        }
        fn.sourceRange = accessor.sourceRange
        emitFunctionBody(
            fn: fn,
            parameters: [],
            parameterStartIndex: 1
        ) {
            switch accessor.body {
            case let .Block(statements):
                visitStatements(statements)
                emitFunctionNormalExit()
            case let .Expression(expression):
                emitReturn(visitExpression(expression))
            }
        } prologue: { [self] in
            bindLocal("<self>", fn.parameters[0])
        }
        return nil
    }

    private func emitFunctionBody(
        fn: TIR.Function,
        parameters: [AST.FunctionDecl.Parameter],
        parameterStartIndex: Int,
        body: () -> Void,
        prologue: (() -> Void)? = nil
    ) {
        let lastFunction = currentFunction
        let lastLabelMap = labelMap
        let lastLoopLabelMap = loopLabelMap
        let lastLoopTargetMap = loopTargetMap
        let lastLoopTargetCache = loopTargetCache
        let lastLoopStack = loopStack
        let lastDeferDomainStack = deferDomainStack
        labelMap = [:]
        loopLabelMap = [:]
        loopTargetMap = [:]
        loopTargetCache = [:]
        loopStack = []
        deferDomainStack = []

        currentFunction = fn
        variableMap[ObjectIdentifier(fn)] = [:]
        pushScope()
        deferDomainStack.append(DeferDomain())

        newBlock("entry")

        if let prologue {
            prologue()
        }

        for (index, parameter) in parameters.enumerated() {
            let name = mangleVariable(parameter.name.value)
            let alloc = at(
                builder!.buildAllocStack(
                    allocatedType: lowerType(parameter.symbol!.type).id,
                    name: name
                )
            )
            at(builder!.buildStore(value: fn.parameters[parameterStartIndex + index], to: alloc.result))
            bindLocal(parameter.name.value, alloc.result)
        }

        body()

        currentFunction = lastFunction
        labelMap = lastLabelMap
        loopLabelMap = lastLoopLabelMap
        loopTargetMap = lastLoopTargetMap
        loopTargetCache = lastLoopTargetCache
        loopStack = lastLoopStack
        deferDomainStack = lastDeferDomainStack
        variableMap.removeValue(forKey: ObjectIdentifier(fn))
        popScope()
    }

    @discardableResult
    public override func visitReturn(_ ret: AST.Return, additional _: Any? = nil) -> Any? {
        if let v = ret.value {
            emitReturn(visitExpression(v))
        } else {
            emitReturn()
        }
        return nil
    }

    @discardableResult
    public override func visitDefer(_ deferStatement: AST.Defer, additional _: Any? = nil) -> Any? {
        deferDomainStack.last?.defers.append(deferStatement)
        return nil
    }

    @discardableResult
    public override func visitVariableDecl(_ variableDecl: AST.VariableDecl, additional: Any? = nil) -> Any? {
        guard let builder, let symbol = variableDecl.symbol else {
            fatalError("unreachable")
        }
        switch symbol.kind {
        case .Global:
            let global = gen.globalsBySymbol[symbol.id]!
            global.sourceRange = variableDecl.sourceRange
            if let initializer = variableDecl.initializer {
                guard let initializerId = global.initializer,
                      let initializerFunction = gen.registry.functions[initializerId]
                else {
                    fatalError("unreachable")
                }
                let lastInsertPoint = builder.insertPoint
                let lastFunction = currentFunction

                currentFunction = initializerFunction
                initializerFunction.sourceRange = variableDecl.sourceRange

                newBlock("entry")
                let v = visitExpression(initializer)
                let addr = at(builder.buildGlobalAddr(global: global))
                at(builder.buildStore(value: v, to: addr))
                at(builder.buildReturn())

                builder.insertPoint = lastInsertPoint
                currentFunction = lastFunction
            }
        case .Local:
            let name = mangleVariable(variableDecl.name.value)
            if symbol.kind == .Free {
                let alloc = builder.buildAllocCell(
                    allocatedType: lowerType(symbol.type).id,
                    name: name
                )
                bindLocal(variableDecl.name.value, alloc.result)
                if let initializer = variableDecl.initializer {
                    builder.buildStore(
                        value: visitExpression(initializer), to: alloc.result
                    )
                }
            } else {
                let alloc = builder.buildAllocStack(
                    allocatedType: lowerType(symbol.type).id,
                    name: name
                )
                bindLocal(variableDecl.name.value, alloc.result)
                if let initializer = variableDecl.initializer {
                    builder.buildStore(
                        value: visitExpression(initializer), to: alloc.result
                    )
                }
            }
        default:
            break
        }
        for accessor in variableDecl.accessors {
            visit(accessor, additional: additional)
        }
        return nil
    }

    @discardableResult
    public override func visitLoop(_ loopStatement: AST.Loop, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let loopTarget: LoopTarget = if let labels = loopLabelMap[ObjectIdentifier(loopStatement)],
                                        let first = labels.first,
                                        let target = loopTargetMap[first]
        {
            target
        } else {
            LoopTarget()
        }
        loopStack.append(loopTarget)
        pushScope()
        let block = buildBlock()
        let nextBlock = buildBlock()
        loopTarget.nextBlock = nextBlock

        at(builder.buildBranch(to: block))

        builder.insertPoint = block
        let domain = DeferDomain()
        deferDomainStack.append(domain)
        visitStatements(loopStatement.body)
        emitDomainExit(domain) {
            at(builder.buildBranch(to: block))
        }
        deferDomainStack.removeLast()

        builder.insertPoint = nextBlock
        popScope()
        loopStack.removeLast()
        return nil
    }

    @discardableResult
    public override func visitWhile(_ whileStatement: AST.While, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let loopTarget: LoopTarget = if let labels = loopLabelMap[ObjectIdentifier(whileStatement)],
                                        let first = labels.first,
                                        let target = loopTargetMap[first]
        {
            target
        } else {
            LoopTarget()
        }
        loopStack.append(loopTarget)
        pushScope()
        let condBlock = buildBlock()
        let thenBlock = buildBlock()
        let nextBlock = buildBlock()
        loopTarget.condBlock = condBlock
        loopTarget.nextBlock = nextBlock

        at(builder.buildBranch(to: condBlock))

        builder.insertPoint = condBlock
        let cond = visitExpression(whileStatement.condition)
        at(
            builder.buildConditionalBranch(
                condition: cond, trueBranch: thenBlock,
                falseBranch: nextBlock
            )
        )

        builder.insertPoint = thenBlock
        let domain = DeferDomain()
        deferDomainStack.append(domain)
        visitStatements(whileStatement.body)
        emitDomainExit(domain) {
            at(builder.buildBranch(to: condBlock))
        }
        deferDomainStack.removeLast()

        builder.insertPoint = nextBlock
        popScope()
        loopStack.removeLast()
        return nil
    }

    @discardableResult
    public override func visitRepeatWhile(_ repeatWhile: AST.RepeatWhile, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let loopTarget: LoopTarget = if let labels = loopLabelMap[ObjectIdentifier(repeatWhile)],
                                        let first = labels.first,
                                        let target = loopTargetMap[first]
        {
            target
        } else {
            LoopTarget()
        }
        loopStack.append(loopTarget)
        pushScope()
        let bodyBlock = buildBlock()
        let condBlock = buildBlock()
        let nextBlock = buildBlock()
        loopTarget.condBlock = condBlock
        loopTarget.nextBlock = nextBlock

        at(builder.buildBranch(to: bodyBlock))

        builder.insertPoint = bodyBlock
        let domain = DeferDomain()
        deferDomainStack.append(domain)
        visitStatements(repeatWhile.body)
        emitDomainExit(domain) {
            at(builder.buildBranch(to: condBlock))
        }
        deferDomainStack.removeLast()
        builder.insertPoint = condBlock
        let cond = visitExpression(repeatWhile.condition)
        at(
            builder.buildConditionalBranch(
                condition: cond, trueBranch: bodyBlock,
                falseBranch: nextBlock
            )
        )

        builder.insertPoint = nextBlock
        popScope()
        loopStack.removeLast()
        return nil
    }

    @discardableResult
    public override func visitGoto(_ gotoStatement: AST.Goto, additional _: Any? = nil) -> Any? {
        let target = getLabelTarget(gotoStatement.label.value)
        buildBranchIfOpen(to: target.block)
        return nil
    }

    @discardableResult
    public override func visitBreak(_ breakStatement: AST.Break, additional _: Any? = nil) -> Any? {
        let target = if let label = breakStatement.label?.value {
            loopTargetMap[label]!
        } else {
            loopStack.last!
        }
        buildBranchIfOpen(to: target.nextBlock!)
        return nil
    }

    public override func visitContinue(_ continueStatement: AST.Continue, additional _: Any? = nil) -> Any? {
        let target = if let label = continueStatement.label?.value {
            loopTargetMap[label]!
        } else {
            loopStack.last!
        }
        buildBranchIfOpen(to: target.condBlock!)
        return nil
    }

    @discardableResult
    public override func visitGuard(_ guardStatement: AST.Guard, additional: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let falseBlock = buildBlock()
        let trueBlock = buildBlock()
        let cond = visitExpression(guardStatement.condition)
        at(
            builder.buildConditionalBranch(
                condition: cond, trueBranch: trueBlock,
                falseBranch: falseBlock
            )
        )
        builder.insertPoint = falseBlock
        pushScope()
        let domain = DeferDomain()
        deferDomainStack.append(domain)
        visitStatements(guardStatement.body, additional: additional)
        emitDomainExit(domain) {
            at(builder.buildBranch(to: trueBlock))
        }
        deferDomainStack.removeLast()
        popScope()
        builder.insertPoint = trueBlock
        return nil
    }

    @discardableResult
    public override func visitLabeledStatement(
        _ labeledStatement: AST.LabeledStatement,
        additional: Any? = nil
    ) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let label = labeledStatement.label.value
        let target = getLabelTarget(label)
        target.block.sourceRange = sourceRange(of: labeledStatement.label) ?? labeledStatement.sourceRange
        if isInsertPointOpen, builder.insertPoint !== target.block {
            at(builder.buildBranch(to: target.block))
        }
        builder.insertPoint = target.block
        var body = labeledStatement.body
        if let labeled = body as? AST.LabeledStatement,
           let inner = labeled.innerLoop
        {
            body = inner
        }
        if body.isLoop {
            let key = ObjectIdentifier(body)
            loopLabelMap[key, default: []].append(label)
            if let loopTarget = loopTargetCache[key] {
                loopTargetMap[label] = loopTarget
            } else {
                let loopTarget = LoopTarget()
                loopTargetMap[label] = loopTarget
                loopTargetCache[key] = loopTarget
            }
        }
        return visit(labeledStatement.body, additional: additional)
    }

    @discardableResult
    public override func visitExpressionStatement(
        _ expressionStatement: AST.ExpressionStatement,
        additional: Any? = nil
    ) -> Any? {
        visit(expressionStatement.expression, additional: additional)
    }

    @discardableResult
    public override func visitEmptyStatement(_: AST.EmptyStatement, additional _: Any? = nil) -> Any? {
        nil
    }

    @discardableResult
    public override func visitErrorExpressionStatement(
        _: AST.ErrorExpressionStatement,
        additional _: Any? = nil
    ) -> Any? {
        nil
    }

    @discardableResult
    public override func visitErrorExpression(_: AST.ErrorExpression, additional _: Any? = nil) -> Any? {
        nil
    }

    @discardableResult
    public override func visitParenthetical(
        _ parentheticalExpression: AST.Parenthetical,
        additional _: Any? = nil
    ) -> Any? {
        visit(parentheticalExpression.inner)
    }

    @discardableResult
    public override func visitIntegerLiteral(_ integerLiteral: AST.IntegerLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(integerLiteral.ty)
        if let primitive = type as? TIRType.PrimitiveType {
            if primitive.kind == .Float {
                return at(
                    builder.buildFloatLiteral(
                        value: Double(integerLiteral.value),
                        ty: type.id
                    )
                )
            } else {
                return at(
                    builder.buildIntegerLiteral(
                        value: UInt64(integerLiteral.value),
                        ty: type.id
                    )
                )
            }
        } else {
            fatalError()
        }
    }

    @discardableResult
    public override func visitFloatLiteral(_ floatLiteral: AST.FloatLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(floatLiteral.ty)
        return at(builder.buildFloatLiteral(value: floatLiteral.value, ty: type.id))
    }

    @discardableResult
    public override func visitBoolLiteral(_ boolLiteral: AST.BoolLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(boolLiteral.ty)
        return at(builder.buildBoolLiteral(value: boolLiteral.value, ty: type.id))
    }

    @discardableResult
    public override func visitCharLiteral(_ charLiteral: AST.CharLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(charLiteral.ty)
        return at(builder.buildCharLiteral(value: charLiteral.value, ty: type.id))
    }

    @discardableResult
    public override func visitStringLiteral(_ stringLiteral: AST.StringLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(stringLiteral.ty)
        return at(builder.buildStringLiteral(value: stringLiteral.token.value, ty: type.id))
    }

    @discardableResult
    public override func visitNullptrLiteral(
        _ nullPointerLiteral: AST.NullptrLiteral,
        additional _: Any? = nil
    ) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let type = lowerType(nullPointerLiteral.ty)
        return at(builder.buildNullptrLiteral(ty: type.id))
    }

    @discardableResult
    public override func visitNullLiteral(_ nullLiteral: AST.NullLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let ty = lowerType(nullLiteral.ty).id
        return at(builder.buildNullptrLiteral(ty: ty))
    }

    @discardableResult
    public override func visitVoidLiteral(_ voidLiteral: AST.VoidLiteral, additional _: Any? = nil) -> Any? {
        guard let builder else {
            return nil
        }
        return at(builder.buildVoidLiteral(ty: lowerType(voidLiteral.ty).id))
    }

    @discardableResult
    public override func visitTuple(_ tuple: AST.Tuple, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let elements = tuple.elements.map {
            visitExpression($0.value)
        }
        let elementsType: TIRType.TIRType = if let ty = tuple.ty {
            lowerType(ty)
        } else {
            gen.registry.tupleType(elements: elements.enumerated().map { index, value in
                TIRType.TupleType.Element(label: tuple.elements[index].label?.value, type: value.ty)
            })
        }
        return builder.buildTupleValue(elements: elements, ty: elementsType.id).result
    }

    @discardableResult
    public override func visitVariable(_ variable: AST.Variable, additional _: Any? = nil) -> Any? {
        guard let builder,
              let symbol = variable.symbol
        else {
            fatalError("unreachable")
        }
        switch symbol {
        case let functionSymbol as Symbol.FunctionSymbol:
            if variable.willBeCalled {
                switch functionSymbol.kind {
                case .Initializer:
                    guard let memberOf = functionSymbol.memberOf,
                          let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
                          let typeId = nominalTypeSymbol.typeId,
                          let type = context.typeTable[typeId]
                    else {
                        fatalError()
                    }
                    let ref = functionRefValue(functionSymbol, at: variable.sourceRange)
                    return builder.buildObjectConstruction(
                        initializer: ref,
                        objectTy: lowerType(type).id,
                        functionTy: lowerType(functionSymbol.functionType).id
                    )

                case .Method:
                    let obj = getSelf()
                    let method = functionValue(of: functionSymbol, obj: obj, sourceRange: variable.sourceRange)
                    return builder.buildObjectBinding(
                        object: obj,
                        method: method,
                        ty: lowerType(functionSymbol.functionType).id
                    )

                default:
                    let ref = functionRefValue(functionSymbol, at: variable.sourceRange)
                    return ref
                }
            } else {
                let ref = functionRefValue(
                    functionSymbol, at: variable.sourceRange,
                    ty: variable.ty.flatMap {
                        $0 is TrussType.ClosureType ? lowerType($0).id : nil
                    }
                )
                return builder.buildClosure(function: ref, captures: []).result
            }
        case let nominal as Symbol.NominalTypeSymbol:
            guard variable.willBeCalled,
                  let classSymbol = nominal as? Symbol.ClassSymbol,
                  let defaultInitializer = gen.defaultInitializers[ObjectIdentifier(classSymbol)],
                  let typeId = classSymbol.typeId,
                  let type = context.typeTable[typeId]
            else {
                fatalError()
            }
            let ref = TIR.FunctionRef(
                functionId: defaultInitializer.id, ty: defaultInitializer.ty,
                name: defaultInitializer.name
            )
            return builder.buildObjectConstruction(
                initializer: ref,
                objectTy: lowerType(type).id,
                functionTy: defaultInitializer.ty
            )
        case is Symbol.SelfSymbol:
            let v = getSelf()
            if variable.isLeftValue {
                return v
            } else {
                let inst = builder.buildLoad(ptr: v)
                return inst.result
            }
        case let variableSymbol as Symbol.VariableSymbol:
            switch variableSymbol.kind {
            case .Global, .StaticProperty:
                let addr = at(builder.buildGlobalAddr(global: gen.globalsBySymbol[variableSymbol.id]!))
                if variable.isLeftValue {
                    return addr
                }
                return builder.buildLoad(ptr: addr).result
            case .Local:
                let addr = lookupLocal(variable.name.value)!
                if variable.isLeftValue {
                    return addr
                }
                return builder.buildLoad(ptr: addr).result
            case .Property:
                let selfValue = getSelf()
                if variable.isLeftValue {
                    let getter: TIR.Value? = if let getterSymbol = variableSymbol.accessors[.Get] {
                        functionValue(
                            of: getterSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                    } else {
                        nil
                    }
                    let setter: TIR.Value? = if let setterSymbol = variableSymbol.accessors[.Set] {
                        functionValue(
                            of: setterSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                    } else {
                        nil
                    }
                    let willSetter: TIR.Value? = if let willSetterSymbol = variableSymbol.accessors[.WillSet] {
                        functionValue(
                            of: willSetterSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                    } else {
                        nil
                    }
                    let didSetter: TIR.Value? = if let didSetterSymbol = variableSymbol.accessors[.DidSet] {
                        functionValue(
                            of: didSetterSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                    } else {
                        nil
                    }
                    let slot: TIR.Value? = if setter == nil {
                        propertyValue(
                            of: variableSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                    } else {
                        nil
                    }
                    return builder.buildPropertyBinding(
                        object: selfValue,
                        slot: slot,
                        getter: getter,
                        setter: setter,
                        willSetter: willSetter,
                        didSetter: didSetter
                    )
                } else {
                    if let getterSymbol = variableSymbol.accessors[.Get] {
                        let getter = functionValue(
                            of: getterSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                        return builder.buildCall(
                            callee: getter,
                            arguments: [selfValue]
                        ).result
                    } else {
                        let slot = propertyValue(
                            of: variableSymbol,
                            obj: selfValue,
                            sourceRange: variable.sourceRange
                        )
                        return builder.buildLoad(ptr: slot).result
                    }
                }
            case .Free:
                fatalError()
            }
        default:
            fatalError()
        }
    }

    @discardableResult
    public override func visitMemberAccess(_ memberAccess: AST.MemberAccess, additional _: Any? = nil) -> Any? {
        guard let builder, let symbol = memberAccess.symbol else {
            fatalError("unreachable")
        }
        switch symbol {
        case let functionSymbol as Symbol.FunctionSymbol:
            if memberAccess.willBeCalled {
                switch functionSymbol.kind {
                case .Initializer:
                    guard let memberOf = functionSymbol.memberOf,
                          let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
                          let typeId = nominalTypeSymbol.typeId,
                          let type = context.typeTable[typeId]
                    else {
                        fatalError()
                    }
                    let ref = functionRefValue(functionSymbol, at: memberAccess.sourceRange)
                    return builder.buildObjectConstruction(
                        initializer: ref,
                        objectTy: lowerType(type).id,
                        functionTy: lowerType(functionSymbol.functionType).id
                    )

                case .Method:
                    let obj = visitExpression(memberAccess.object)
                    let method = functionValue(of: functionSymbol, obj: obj, sourceRange: memberAccess.sourceRange)
                    return builder.buildObjectBinding(
                        object: obj,
                        method: method,
                        ty: lowerType(functionSymbol.functionType).id
                    )

                default:
                    let ref = functionRefValue(functionSymbol, at: memberAccess.sourceRange)
                    return ref
                }
            } else {
                let ref = functionRefValue(
                    functionSymbol, at: memberAccess.sourceRange,
                    ty: memberAccess.ty.flatMap {
                        $0 is TrussType.ClosureType ? lowerType($0).id : nil
                    }
                )
                return builder.buildClosure(function: ref, captures: []).result
            }
        case let variableSymbol as Symbol.VariableSymbol:
            let addr: TIR.Value
            switch variableSymbol.kind {
            case .Global, .StaticProperty:
                addr = at(builder.buildGlobalAddr(global: gen.globalsBySymbol[variableSymbol.id]!))
            case .Property:
                let obj = visitExpression(memberAccess.object)
                if memberAccess.isLeftValue {
                    let getter: TIR.Value? = if let getterSymbol = variableSymbol.accessors[.Get] {
                        functionValue(
                            of: getterSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                    } else {
                        nil
                    }
                    let setter: TIR.Value? = if let setterSymbol = variableSymbol.accessors[.Set] {
                        functionValue(
                            of: setterSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                    } else {
                        nil
                    }
                    let willSetter: TIR.Value? = if let willSetterSymbol = variableSymbol.accessors[.WillSet] {
                        functionValue(
                            of: willSetterSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                    } else {
                        nil
                    }
                    let didSetter: TIR.Value? = if let didSetterSymbol = variableSymbol.accessors[.DidSet] {
                        functionValue(
                            of: didSetterSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                    } else {
                        nil
                    }
                    let slot: TIR.Value? = if setter == nil {
                        propertyValue(
                            of: variableSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                    } else {
                        nil
                    }
                    return builder.buildPropertyBinding(
                        object: obj,
                        slot: slot,
                        getter: getter,
                        setter: setter,
                        willSetter: willSetter,
                        didSetter: didSetter
                    )
                } else {
                    if let getterSymbol = variableSymbol.accessors[.Get] {
                        let getter = functionValue(
                            of: getterSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                        return builder.buildCall(
                            callee: getter,
                            arguments: [obj]
                        ).result
                    } else {
                        let slot = propertyValue(
                            of: variableSymbol,
                            obj: obj,
                            sourceRange: memberAccess.sourceRange
                        )
                        return builder.buildLoad(ptr: slot).result
                    }
                }
            case .Local, .Free:
                fatalError("unreachable")
            }
            if memberAccess.isLeftValue {
                return addr
            }
            let load = builder.buildLoad(ptr: addr)
            return load.result
        case let caseSymbol as Symbol.CaseSymbol:
            guard let parentId = caseSymbol.memberOf,
                  let parent = context.id2Symbol[parentId] as? Symbol.NominalTypeSymbol,
                  let parentType = parent.typeId.flatMap({ context.typeTable[$0] }),
                  let enumType = gen.registry.types[gen.typeLower.lower(parentType).id] as? TIRType.EnumType,
                  let tag = enumType.cases.firstIndex(where: { $0.name == caseSymbol.name })
            else {
                fatalError()
            }
            if caseSymbol.associatedTypes.isEmpty {
                return builder.buildEnumValue(caseIndex: tag, payload: nil, ty: enumType.id).result
            } else {
                return builder.buildEnumValueConstruction(ty: enumType.id, index: tag, symbol: caseSymbol)
            }
        default:
            guard let memberOf = symbol.memberOf,
                  let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
            else {
                fatalError()
            }
            switch nominalTypeSymbol {
            case is Symbol.StructSymbol:
                break
            default:
                break
            }
        }
        return nil
    }

    @discardableResult
    public override func visitImplicitMemberAccess(
        _ implicitMemberAccess: AST.ImplicitMemberAccess,
        additional: Any? = nil
    ) -> Any? {
        guard let builder, let symbol = implicitMemberAccess.symbol else {
            fatalError("unreachable")
        }
        switch symbol {
        case let functionSymbol as Symbol.FunctionSymbol:
            if implicitMemberAccess.willBeCalled {
                switch functionSymbol.kind {
                case .Initializer:
                    guard let memberOf = functionSymbol.memberOf,
                          let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
                          let typeId = nominalTypeSymbol.typeId,
                          let type = context.typeTable[typeId]
                    else {
                        fatalError()
                    }
                    let ref = functionRefValue(functionSymbol, at: implicitMemberAccess.sourceRange)
                    return builder.buildObjectConstruction(
                        initializer: ref,
                        objectTy: lowerType(type).id,
                        functionTy: lowerType(functionSymbol.functionType).id
                    )
                default:
                    let ref = functionRefValue(functionSymbol, at: implicitMemberAccess.sourceRange)
                    return ref
                }
            } else {
                let ref = functionRefValue(
                    functionSymbol, at: implicitMemberAccess.sourceRange,
                    ty: implicitMemberAccess.ty.flatMap {
                        $0 is TrussType.ClosureType ? lowerType($0).id : nil
                    }
                )
                return builder.buildClosure(function: ref, captures: []).result
            }
        case let variableSymbol as Symbol.VariableSymbol:
            guard variableSymbol.kind == .Global || variableSymbol.kind == .StaticProperty else {
                fatalError("unreachable")
            }
            let addr = at(builder.buildGlobalAddr(global: gen.globalsBySymbol[variableSymbol.id]!))
            if implicitMemberAccess.isLeftValue {
                return addr
            }
            let load = builder.buildLoad(ptr: addr)
            return load.result
        case let caseSymbol as Symbol.CaseSymbol:
            guard let parentId = caseSymbol.memberOf,
                  let parent = context.id2Symbol[parentId] as? Symbol.NominalTypeSymbol,
                  let parentType = parent.typeId.flatMap({ context.typeTable[$0] }),
                  let enumType = gen.registry.types[gen.typeLower.lower(parentType).id] as? TIRType.EnumType,
                  let tag = enumType.cases.firstIndex(where: { $0.name == caseSymbol.name })
            else {
                fatalError()
            }
            if caseSymbol.associatedTypes.isEmpty {
                return builder.buildEnumValue(caseIndex: tag, payload: nil, ty: enumType.id).result
            } else {
                return builder.buildEnumValueConstruction(ty: enumType.id, index: tag, symbol: caseSymbol)
            }
        default:
            guard let memberOf = symbol.memberOf,
                  let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
            else {
                fatalError()
            }
            switch nominalTypeSymbol {
            case is Symbol.StructSymbol:
                break
            default:
                break
            }
        }
        return nil
    }

    @discardableResult
    public override func visitCall(_ call: AST.Call, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        if let arith = builtinArithInfo(of: call.callee) {
            let arguments: [TIR.Value] = call.arguments.map {
                visitExpression($0.value)
            }
            return emitBuiltinArith(arith, arguments: arguments)
        }
        let calleeValue = visitExpression(call.callee)
        if let construction = calleeValue as? TIR.EnumValueConstruction {
            return builder.buildEnumValue(
                caseIndex: construction.index,
                payload: enumPayload(of: construction, arguments: call.arguments),
                ty: construction.ty
            )
        }
        let callee: TIR.Value
        let selfParameter: TIR.Value?
        if let construction = calleeValue as? TIR.ObjectConstruction {
            callee = construction.initializer
            guard let ty = gen.registry.type(construction.objectTy) else {
                fatalError()
            }
            if let inPlace = call.inPlace {
                selfParameter = visitExpression(inPlace)
            } else if ty is TIRType.ClassType {
                let alloc = builder.buildAllocHeap(allocatedType: construction.objectTy)
                let slot = builder.buildAllocStack(allocatedType: alloc.result.ty)
                builder.buildStore(value: alloc.result, to: slot.result)
                selfParameter = slot.result
            } else {
                let alloc = builder.buildAllocStack(allocatedType: construction.objectTy)
                selfParameter = alloc.result
            }
        } else if let binding = calleeValue as? TIR.ObjectBinding {
            callee = binding.method
            selfParameter = binding.object
        } else {
            callee = calleeValue
            selfParameter = nil
        }
        let evaluatedArguments = call.arguments.map { visitExpression($0.value) }
        var orderedArguments = evaluatedArguments
        if let mapping = call.argumentMapping, mapping.count == evaluatedArguments.count,
           mapping.allSatisfy({ $0 >= 0 && $0 < evaluatedArguments.count })
        {
            orderedArguments = mapping.map { evaluatedArguments[$0] }
        }
        let arguments = [selfParameter].compactMap { $0 } + orderedArguments
        let inst = builder.buildCall(callee: callee, arguments: arguments)
        if calleeValue is TIR.ObjectConstruction {
            if call.isLeftValue {
                return inst.result
            } else {
                return builder.buildLoad(ptr: inst.result!).result
            }
        } else {
            return inst.result
        }
    }

    @discardableResult
    public override func visitBinary(_ binary: AST.Binary, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let left = visitExpression(binary.left)
        let right = visitExpression(binary.right)
        if binary.operatorToken.kind == .Operator(.Assign) {
            switch left {
            case let propertyBinding as TIR.PropertyBinding:
                if let setter = propertyBinding.setter {
                    builder.buildCall(callee: setter, arguments: [propertyBinding.object, right])
                } else {
                    let slot = propertyBinding.slot!
                    let oldValue: TIR.Value? = if propertyBinding.didSetter != nil {
                        builder.buildLoad(ptr: slot).result
                    } else {
                        nil
                    }
                    if let willSetter = propertyBinding.willSetter {
                        builder.buildCall(callee: willSetter, arguments: [propertyBinding.object, right])
                    }
                    builder.buildStore(value: right, to: slot)
                    if let oldValue {
                        builder.buildCall(
                            callee: propertyBinding.didSetter!,
                            arguments: [
                                propertyBinding.object,
                                oldValue,
                            ]
                        )
                    }
                }
            case let subscriptBinding as TIR.SubscriptBinding:
                builder.buildCall(callee: subscriptBinding.setter, arguments: subscriptBinding.arguments + [right])
            default:
                builder.buildStore(value: right, to: left)
            }
            return right
        } else {
            guard let symbol = binary.symbol else {
                fatalError("unreachable")
            }
            let f = functionRefValue(symbol, at: binary.sourceRange)
            let inst = builder.buildCall(
                callee: f,
                arguments: [left, right]
            )
            return inst.result
        }
    }

    @discardableResult
    public override func visitPrefix(_ prefix: AST.Prefix, additional _: Any? = nil) -> Any? {
        guard let builder, let symbol = prefix.symbol else {
            return nil
        }
        if symbol.isBuiltin {
            if let arith = arithOp(named: builtinOpName(of: symbol)) {
                let operand = visitExpression(prefix.expression)
                return builder.buildUnaryArith(op: arith, operand: operand).result
            }
        }
        let callee = functionRefValue(symbol, at: prefix.sourceRange)
        let operand = visitExpression(prefix.expression)
        return builder.buildCall(callee: callee, arguments: [operand]).result
    }

    @discardableResult
    public override func visitPostfix(_ postfix: AST.Postfix, additional _: Any? = nil) -> Any? {
        guard let builder, let symbol = postfix.symbol else {
            return nil
        }
        let callee = functionRefValue(symbol, at: postfix.sourceRange)
        let operand = visitExpression(postfix.expression)
        return builder.buildCall(callee: callee, arguments: [operand]).result
    }

    @discardableResult
    public override func visitSubscript(_ subscriptExpr: AST.Subscript, additional _: Any? = nil) -> Any? {
        guard let builder, let symbol = subscriptExpr.symbol else {
            return nil
        }
        let obj = visitExpression(subscriptExpr.base)
        let args = [obj] + subscriptExpr.arguments.map {
            visitExpression($0.value)
        }
        if subscriptExpr.isLeftValue {
            let getter = functionValue(of: symbol.getter, obj: obj, sourceRange: subscriptExpr.sourceRange)
            let setter = functionValue(of: symbol.setter!, obj: obj, sourceRange: subscriptExpr.sourceRange)
            return builder.buildSubscriptBinding(
                object: obj,
                arguments: args,
                getter: getter,
                setter: setter
            )
        } else {
            let getter = functionValue(of: symbol.getter, obj: obj, sourceRange: subscriptExpr.sourceRange)
            return builder.buildCall(callee: getter, arguments: args)
        }
    }

    @discardableResult
    public override func visitIf(_ ifExpression: AST.If, additional: Any? = nil) -> Any? {
        guard let builder, isInsertPointOpen else {
            return nil
        }
        let isVoid = ifExpression.ty is TrussType.VoidType
        let resultType = lowerType(ifExpression.ty).id
        let thenBlock = buildBlock()
        let elseBlock = ifExpression.elseKind != nil ? buildBlock() : nil
        let resultBlock = buildBlock(parameters: isVoid ? [] : [("result", resultType)])
        let cond = visitExpression(ifExpression.condition)
        at(
            builder.buildConditionalBranch(
                condition: cond,
                trueBranch: thenBlock,
                falseBranch: elseBlock ?? resultBlock
            )
        )
        var thenReachesResult = false
        builder.insertPoint = thenBlock
        pushScope()
        let thenDomain = DeferDomain()
        deferDomainStack.append(thenDomain)
        let v = visitBlock(ifExpression.then)
        emitDomainExit(thenDomain) {
            if let v, !isVoid {
                thenReachesResult = buildBranchIfOpen(
                    to: resultBlock, arguments: [v]
                )
            } else {
                thenReachesResult = buildBranchIfOpen(to: resultBlock)
            }
        }
        deferDomainStack.removeLast()
        popScope()

        var elseReachesResult = elseBlock == nil
        if let elseKind = ifExpression.elseKind {
            builder.insertPoint = elseBlock
            pushScope()
            let elseDomain = DeferDomain()
            deferDomainStack.append(elseDomain)
            let v2: TIR.Value? = switch elseKind {
            case let .Block(statements):
                visitBlock(statements)
            case let .If(ifExpr):
                visitIf(ifExpr, additional: additional) as? TIR.Value
            }
            emitDomainExit(elseDomain) {
                if let v2, !isVoid {
                    elseReachesResult = buildBranchIfOpen(
                        to: resultBlock, arguments: [v2]
                    )
                } else {
                    elseReachesResult = buildBranchIfOpen(to: resultBlock)
                }
            }
            deferDomainStack.removeLast()
            popScope()
        }

        builder.insertPoint = resultBlock
        if !thenReachesResult, !elseReachesResult {
            at(builder.buildUnreachable())
        }
        return if isVoid {
            nil
        } else {
            resultBlock.parameters[0]
        }
    }

    @discardableResult
    public override func visitDereference(_ dereference: AST.Dereference, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let value = visitExpression(dereference.expression)
        let address: TIR.Value = if isAddressType(value.ty) {
            value
        } else {
            at(builder.buildPointerToAddress(pointer: value)).result
        }
        if dereference.isLeftValue {
            return address
        } else {
            let load = builder.buildLoad(ptr: address)
            return load.result
        }
    }

    @discardableResult
    public override func visitAddressOf(_ addressOf: AST.AddressOf, additional: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let address = visitExpression(addressOf.expression)
        guard isAddressType(address.ty) else {
            return address
        }
        return at(builder.buildAddressToPointer(address: address)).result
    }

    @discardableResult
    public override func visitSelfExpression(_ selfExpression: AST.SelfExpression, additional _: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let v = getSelf()
        if selfExpression.isLeftValue {
            return v
        } else {
            let inst = builder.buildLoad(ptr: v)
            return inst.result
        }
    }

    @discardableResult
    public override func visitSuperExpression(
        _ superExpression: AST.SuperExpression,
        additional _: Any? = nil
    ) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let v = getSelf()
        if superExpression.isLeftValue {
            return v
        } else {
            let inst = builder.buildLoad(ptr: v)
            return inst.result
        }
    }

    @discardableResult
    public override func visitSelfType(_ selfTypeExpression: AST.SelfType, additional: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        guard let ty = selfTypeExpression.ty,
              let nominal = ty as? TrussType.NominalType,
              let metadataId = gen.typeLower.metadataId(for: nominal)
        else {
            fatalError()
        }
        return builder.buildTypeMetadataConstant(
            type: gen.typeLower.lower(ty).id, metadata: metadataId
        ).result
    }

    @discardableResult
    public override func visitCast(_ castExpression: AST.Cast, additional: Any? = nil) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        let value = visitExpression(castExpression.left)
        switch castExpression.kind {
        case .Is:
            switch castExpression.staticIsResult {
            case .StaticTrue:
                return builder.buildBoolLiteral(
                    value: true,
                    ty: gen.registry.primitiveType(kind: .Bool, bitWidth: 1).id
                )
            case .StaticFalse:
                return builder.buildBoolLiteral(
                    value: false,
                    ty: gen.registry.primitiveType(kind: .Bool, bitWidth: 1).id
                )
            case nil:
                guard let target = castExpression.right.ty,
                      let check = emitIsInstanceCheck(value: value, target: target)
                else {
                    fatalError("type lowering: a dynamic 'is' check requires a class target with registered metadata")
                }
                return check.result
            }
        case .As:
            guard let target = castExpression.right.ty else {
                fatalError("type lowering: an 'as' cast requires a resolved target type")
            }
            switch castExpression.staticAsResult {
            case .Upcast:
                return builder.buildUpcast(value: value, to: lowerType(target).id).result
            case .Numeric:
                guard let source = primitiveType(of: castExpression.left.ty),
                      let targetPrimitive = primitiveType(of: target)
                else {
                    fatalError("unreachable")
                }
                guard let op = numericCastOp(from: source, to: targetPrimitive) else {
                    return value
                }
                return builder.buildNumericCast(value: value, op: op, to: lowerType(target).id).result
            case nil:
                fatalError(
                    "type lowering: unsupported 'as' cast from"
                        + " '\(typeText(of: castExpression.left.ty))' to '\(typeText(of: target))'"
                )
            }
        case .AsExclamation:
            guard let target = castExpression.right.ty else {
                fatalError("type lowering: an 'as!' cast requires a resolved target type")
            }
            if case .Upcast = castExpression.staticAsResult {
                return builder.buildUpcast(value: value, to: lowerType(target).id).result
            }
            guard let check = emitIsInstanceCheck(value: value, target: target) else {
                fatalError("type lowering: an 'as!' downcast requires a class target with registered metadata")
            }
            return emitCheckedDowncast(value: value, check: check, target: target)
        case .AsBitCast:
            guard let target = castExpression.right.ty else {
                fatalError("type lowering: an 'as!!' cast requires a resolved target type")
            }
            return builder.buildBitCast(value: value, to: lowerType(target).id).result
        case .OptionalAs:
            fatalError("type lowering: 'as?' is not implemented yet")
        }
    }

    @discardableResult
    public override func visitSizeofExpression(
        _ sizeofExpression: AST.SizeofExpression,
        additional: Any? = nil
    ) -> Any? {
        guard let builder else {
            fatalError("unreachable")
        }
        guard let ty = sizeofExpression.typeType,
              let nominal = ty as? TrussType.NominalType,
              let metadataId = gen.typeLower.metadataId(for: nominal)
        else {
            fatalError()
        }
        return builder.buildTypeMetadataConstant(
            type: gen.typeLower.lower(ty).id, metadata: metadataId
        ).result
    }

    /*
     * This method needn't do anything because a sequential expression will be lowered in TrussOperator.
     */
    @discardableResult
    public override func visitSequential(_ sequentialExpression: AST.Sequential, additional: Any? = nil) -> Any? {
        nil
    }

    @discardableResult
    private func visitBlock(_ statements: [AST.Statement], additional: Any? = nil) -> TIR.Value? {
        var result: TIR.Value?
        for (index, statement) in statements.enumerated() {
            if !(statement is AST.LabeledStatement) {
                openInsertBlockIfNeeded(at: statement.sourceRange)
            }
            if index == statements.count - 1,
               let expressionStatement = statement as? AST.ExpressionStatement,
               !(expressionStatement.expression.ty is TrussType.VoidType)
            {
                result = visitExpression(expressionStatement.expression)
                continue
            }
            visit(statement, additional: additional)
        }
        return result
    }

    private func visitStatements(_ statements: [AST.Statement], additional: Any? = nil) {
        for statement in statements {
            if !(statement is AST.LabeledStatement) {
                openInsertBlockIfNeeded(at: statement.sourceRange)
            }
            visit(statement, additional: additional)
        }
    }

    @discardableResult
    private func newBlock(
        _ name: String? = nil,
        parameters: [(name: String, ty: Id.TIRTypeId)] = []
    ) -> TIR.BasicBlock {
        guard let builder else {
            fatalError("unreachable")
        }
        let block = buildBlock(name, parameters: parameters)
        builder.insertPoint = block
        return block
    }

    @discardableResult
    private func buildBlock(
        _ name: String? = nil,
        parameters: [(name: String, ty: Id.TIRTypeId)] = []
    ) -> TIR.BasicBlock {
        guard let currentFunction else {
            fatalError("unreachable")
        }
        let blockName = name ?? "bb\(currentFunction.basicBlocks.count)"
        let block = currentFunction.addBasicBlock(
            name: blockName,
            parameters: parameters
        )
        block.sourceRange = currentRange
        return block
    }

    private func mangleVariable(_ name: String) -> String {
        guard let currentFunction else {
            fatalError("unreachable")
        }
        var varMap = variableMap[ObjectIdentifier(currentFunction), default: [:]]
        let count = varMap[name, default: 0]
        let mangledName = "\(name)_\(count)"
        varMap[name] = count + 1
        variableMap[ObjectIdentifier(currentFunction)] = varMap
        return mangledName
    }

    private var isInsertPointOpen: Bool {
        guard let insertPoint = builder?.insertPoint else {
            return true
        }
        return !insertPoint.isTerminated
    }

    private func openInsertBlockIfNeeded(at range: SourceRange? = nil) {
        guard let builder, let insertPoint = builder.insertPoint, insertPoint.isTerminated else {
            return
        }
        let block = buildBlock()
        if let range, isKnown(range) {
            block.sourceRange = range
        }
        builder.insertPoint = block
    }

    @discardableResult
    private func buildBranchIfOpen(to target: TIR.BasicBlock, arguments: [TIR.Value] = []) -> Bool {
        guard let builder, isInsertPointOpen else {
            return false
        }
        at(builder.buildBranch(to: target, arguments: arguments))
        return true
    }

    private var booleanTypeId: Id.TIRTypeId {
        gen.registry.primitiveType(kind: .Bool, bitWidth: 1).id
    }

    private func addressPointee(of typeId: Id.TIRTypeId) -> Id.TIRTypeId? {
        switch gen.registry.types[typeId] {
        case let address as TIRType.AddressType:
            address.pointee
        case let pointer as TIRType.PointerType:
            pointer.pointee
        default:
            nil
        }
    }

    private func isAddressType(_ typeId: Id.TIRTypeId) -> Bool {
        gen.registry.types[typeId] is TIRType.AddressType
    }

    private func implicitReturnValue(in function: TIR.Function) -> TIR.Value? {
        guard !(gen.registry.type(function.returnType) is TIRType.VoidType) else {
            return nil
        }
        guard let selfValue = lookupLocal("<self>"), selfValue.ty == function.returnType else {
            return nil
        }
        return selfValue
    }

    private func returnValue(of value: TIR.Value?, in function: TIR.Function) -> TIR.Value? {
        guard let value else {
            return implicitReturnValue(in: function)
        }
        guard !(gen.registry.type(function.returnType) is TIRType.VoidType) else {
            return nil
        }
        return value
    }

    private func emitReturn(_ value: TIR.Value? = nil) {
        guard let builder, let currentFunction else {
            fatalError("unreachable")
        }
        guard isInsertPointOpen else {
            return
        }
        let value = returnValue(of: value, in: currentFunction)
        let defers = deferDomainStack.reversed().flatMap { $0.defers.reversed() }
        guard !defers.isEmpty else {
            at(builder.buildReturn(value))
            return
        }
        emitDeferChain(defers) {
            at(builder.buildReturn(value))
        }
    }

    private func emitFunctionNormalExit() {
        guard let builder, let currentFunction else {
            fatalError("unreachable")
        }
        guard isInsertPointOpen else {
            return
        }
        let value = implicitReturnValue(in: currentFunction)
        if let domain = deferDomainStack.last, !domain.defers.isEmpty {
            emitDeferChain(Array(domain.defers.reversed())) {
                at(builder.buildReturn(value))
            }
            return
        }
        if gen.registry.type(currentFunction.returnType) is TIRType.VoidType {
            at(builder.buildReturn())
        } else if let value {
            at(builder.buildReturn(value))
        } else {
            at(builder.buildUnreachable())
        }
    }

    private func emitDomainExit(_ domain: DeferDomain, finish: () -> Void) {
        guard isInsertPointOpen else {
            return
        }
        guard !domain.defers.isEmpty else {
            finish()
            return
        }
        emitDeferChain(Array(domain.defers.reversed()), finish: finish)
    }

    private func emitDeferChain(_ defers: [AST.Defer], finish: () -> Void) {
        guard let builder else {
            fatalError("unreachable")
        }
        guard isInsertPointOpen, !defers.isEmpty else {
            return
        }
        let blocks = defers.map { deferStatement in
            let block = buildBlock()
            block.sourceRange = deferStatement.sourceRange
            return block
        }
        at(builder.buildBranch(to: blocks[0]))
        for (index, deferStatement) in defers.enumerated() {
            builder.insertPoint = blocks[index]
            let nextBlock = index + 1 < blocks.count ? blocks[index + 1] : nil
            emitDeferBody(deferStatement, nextBlock: nextBlock, finish: finish)
        }
    }

    private func emitDeferBody(_ deferStatement: AST.Defer, nextBlock: TIR.BasicBlock?, finish: () -> Void) {
        guard let builder else {
            fatalError("unreachable")
        }
        let domain = DeferDomain()
        deferDomainStack.append(domain)
        for statement in deferStatement.body {
            visit(statement)
        }
        if let nextBlock {
            emitDomainExit(domain) {
                at(builder.buildBranch(to: nextBlock))
            }
        } else {
            emitDomainExit(domain, finish: finish)
        }
        deferDomainStack.removeLast()
    }

    private func functionRefValue(
        _ symbol: Symbol.FunctionSymbol, at _: SourceRange, ty: Id.TIRTypeId? = nil
    ) -> TIR.FunctionRef {
        guard let builder else {
            fatalError()
        }
        let function: TIR.Function
        if let existing = gen.functionsBySymbol[symbol.id] {
            function = existing
        } else {
            guard let module = gen.currentModule, let functionType = symbol.functionType else {
                fatalError("unreachable")
            }
            let parameters: [TIR.Parameter] = functionType.parameters.enumerated().map {
                index, parameter in
                TIR.Parameter(ty: gen.typeLower.lower(parameter.type).id, name: "arg\(index)")
            }
            let returnType = lowerType(functionType.returnType)
            function = module.addFunction(
                name: symbol.name,
                parameters: parameters,
                returnType: returnType.id,
                isVariadic: false,
                isExtern: true,
                callingConvention: nil,
                parameterOwnership: ownedConventions(count: parameters.count)
            )
            gen.functionsBySymbol[symbol.id] = function
        }
        return at(builder.buildFunctionRef(function: function, ty: ty ?? function.ty))
    }

    private func getSelf() -> TIR.Value {
        lookupLocal("<self>")!
    }

    private func functionValue(
        of symbol: Symbol.FunctionSymbol,
        obj: TIR.Value?,
        sourceRange: SourceRange
    ) -> TIR.Value {
        guard let builder else {
            fatalError("unreachable")
        }
        guard let memberOf = symbol.memberOf,
              let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
        else {
            fatalError()
        }
        switch nominalTypeSymbol {
        case is Symbol.StructSymbol, is Symbol.EnumSymbol:
            return functionRefValue(symbol, at: sourceRange)
        case is Symbol.ClassSymbol, is Symbol.ActorSymbol:
            let loweredType = lowerType(symbol.functionType).id
            let metadataId = metadata(of: nominalTypeSymbol)
            let metadata = gen.registry.metadata(metadataId)!
            let index = metadata.vtable.enumerated().filter { _, entry in
                entry.name == symbol.name && entry.signature == loweredType
            }.first!.offset
            guard let obj else {
                fatalError()
            }
            return builder.buildVirtualMethod(
                metadata: metadataId,
                index: index,
                selfValue: obj,
                ty: boundFunctionType(of: symbol, selfType: obj.ty)
            ).result
        default:
            fatalError()
        }
    }

    private func boundFunctionType(
        of symbol: Symbol.FunctionSymbol, selfType: Id.TIRTypeId
    ) -> Id.TIRTypeId {
        guard let functionType = symbol.functionType else {
            return lowerType(symbol.functionType).id
        }
        return gen.registry.functionType(
            parameters: [selfType] + functionType.parameters.map { lowerType($0.type).id },
            returnType: lowerType(functionType.returnType).id,
            isVariadic: false,
            parameterOwnership: parameterConventions(
                selfKind: symbol.kind, count: functionType.parameters.count + 1
            )
        ).id
    }

    private func propertyValue(
        of symbol: Symbol.VariableSymbol,
        obj: TIR.Value,
        sourceRange _: SourceRange
    ) -> TIR.Value {
        guard let builder else {
            fatalError("unreachable")
        }
        guard let memberOf = symbol.memberOf,
              let nominalTypeSymbol = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol
        else {
            fatalError()
        }
        switch nominalTypeSymbol {
        case is Symbol.StructSymbol:
            guard let index = gen.typeLower.fieldIndex(of: symbol) else {
                fatalError("unreachable: a struct stored property must have a lowered field index")
            }
            return builder.buildStructElementAddr(base: obj, index: index).result
        case is Symbol.ClassSymbol, is Symbol.ActorSymbol:
            guard let index = gen.typeLower.fieldIndex(of: symbol) else {
                fatalError("unreachable: a class/actor stored property must have a lowered field index")
            }
            return builder.buildClassElementAddr(base: obj, index: index).result
        default:
            fatalError()
        }
    }

    private func builtinOpName(of symbol: Symbol.FunctionSymbol) -> String {
        if symbol.name.hasPrefix("builtin_") {
            String(symbol.name.dropFirst("builtin_".count).prefix { $0 != "_" })
        } else {
            ""
        }
    }

    private func builtinArithInfo(of callee: AST.Expression) -> BuiltinArith? {
        var expr = callee
        if let app = expr as? AST.GenericApplication {
            expr = app.base
        }
        let symbol: Symbol.FunctionSymbol? = if let variable = expr as? AST.Variable {
            variable.symbol as? Symbol.FunctionSymbol ?? variable.overloads?.first
        } else if let member = expr as? AST.MemberAccess {
            member.symbol as? Symbol.FunctionSymbol ?? member.overloads?.first
        } else {
            nil
        }
        guard let symbol, symbol.isBuiltin else {
            return nil
        }
        guard let info = Builtin.builtinFunctionInfo(named: symbol.name) else {
            return nil
        }
        guard let op = arithOp(named: info.opName) else {
            return nil
        }
        let arity = Builtin.unaryArithOpNames.contains(info.opName) ? 1 : 2
        return BuiltinArith(op: op, arity: arity)
    }

    private func arithOp(named name: String) -> TIR.ArithOp? {
        switch name {
        case "add": .Add
        case "sub": .Sub
        case "mul": .Mul
        case "div": .SDiv
        case "rem": .SRem
        case "neg": .Neg
        case "not": .Not
        case "bitnot": .Bitnot
        case "eq": .Eq
        case "ne": .Ne
        case "lt": .Lt
        case "le": .Le
        case "gt": .Gt
        case "ge": .Ge
        default: nil
        }
    }

    private func enumPayload(
        of construction: TIR.EnumValueConstruction, arguments: [AST.LabeledArgument]
    ) -> TIR.Value? {
        guard let builder else {
            fatalError("unreachable")
        }
        let enumType = gen.registry.types[construction.ty] as! TIRType.EnumType
        let caseInfo = enumType.cases[construction.index]
        guard !caseInfo.associatedTypes.isEmpty else {
            return nil
        }
        let evaluated = arguments.map { visitExpression($0.value) }
        let labels = construction.symbol.associatedLabels
        var slots = [TIR.Value?](repeating: nil, count: caseInfo.associatedTypes.count)
        var mapped = 0
        for (position, argument) in arguments.enumerated() {
            let index = argument.label.flatMap { labels.firstIndex(of: $0.value) } ?? mapped
            mapped += 1
            slots[index] = evaluated[position]
        }
        if caseInfo.associatedTypes.count == 1 {
            return slots[0]
        }
        let payloadType = gen.registry.tupleType(elements: caseInfo.associatedTypes.enumerated().map {
            TIRType.TupleType.Element(
                label: labels.indices.contains($0.offset) ? labels[$0.offset] : nil, type: $0.element
            )
        })
        return builder.buildTupleValue(elements: slots.compactMap { $0 }, ty: payloadType.id).result
    }

    private func emitBuiltinArith(_ arith: BuiltinArith, arguments: [TIR.Value]) -> Any? {
        guard let builder else {
            return nil
        }
        if arith.arity == 1, let operand = arguments.first {
            return builder.buildUnaryArith(op: arith.op, operand: operand).result
        }
        if arguments.count >= 2 {
            return builder.buildBinaryArith(op: arith.op, lhs: arguments[0], rhs: arguments[1]).result
        }
        return nil
    }

    private func metadata(of symbol: Symbol.NominalTypeSymbol) -> Id.TIRMetadataId {
        gen.typeLower.metadataId(for: gen.context.typeTable[symbol.typeId!]! as! TrussType.NominalType)!
    }

    private func emitIsInstanceCheck(value: TIR.Value, target: TrussType.TrussType) -> TIR.IsInstance? {
        guard let builder,
              let nominal = target as? TrussType.NominalType,
              let metadataId = gen.typeLower.metadataId(for: nominal)
        else {
            return nil
        }
        let instanceMetadata = builder.buildTypeMetadata(value: value)
        let targetMetadata = builder.buildTypeMetadataConstant(
            type: gen.typeLower.lower(target).id, metadata: metadataId
        )
        return builder.buildIsInstance(
            metadata: instanceMetadata.result, target: targetMetadata.result
        )
    }

    private func emitCheckedDowncast(
        value: TIR.Value, check: TIR.IsInstance, target: TrussType.TrussType
    ) -> TIR.Value {
        guard let builder else {
            fatalError("unreachable")
        }
        let targetId = lowerType(target).id
        let successBlock = buildBlock()
        let failureBlock = buildBlock()
        at(
            builder.buildConditionalBranch(
                condition: check.result, trueBranch: successBlock, falseBranch: failureBlock
            )
        )
        builder.insertPoint = successBlock
        let casted = builder.buildUncheckedRefCast(value: value, to: targetId)
        builder.insertPoint = failureBlock
        builder.buildTrap(message: "cast to \(typeText(of: target)) failed")
        builder.insertPoint = successBlock
        return casted.result
    }

    private func primitiveType(of type: TrussType.TrussType?) -> TIRType.PrimitiveType? {
        guard let type else {
            return nil
        }
        return gen.registry.type(gen.typeLower.lower(type).id) as? TIRType.PrimitiveType
    }

    private func numericCastOp(
        from source: TIRType.PrimitiveType, to target: TIRType.PrimitiveType
    ) -> TIR.NumericCastOp? {
        switch (source.kind, target.kind) {
        case (.Float, .Float):
            guard source.bitWidth != target.bitWidth else {
                return nil
            }
            return source.bitWidth < target.bitWidth ? .FPExt : .FPTrunc
        case (.Float, .Signed):
            return .FPToSI
        case (.Float, .Unsigned), (.Float, .Char), (.Float, .Bool):
            return .FPToUI
        case (.Signed, .Float):
            return .SIToFP
        case (.Unsigned, .Float), (.Char, .Float), (.Bool, .Float):
            return .UIToFP
        default:
            if source.bitWidth == target.bitWidth {
                return nil
            }
            guard source.bitWidth <= target.bitWidth else {
                return .Trunc
            }
            return source.kind == .Signed ? .SExt : .ZExt
        }
    }

    private func typeText(of type: TrussType.TrussType?) -> String {
        if let nominal = type as? TrussType.NominalType {
            return nominal.name
        }
        if let builtin = type as? TrussType.BuiltinType {
            return builtin.name
        }
        if let optional = type as? TrussType.GenericInstantiation,
           let base = optional.base as? TrussType.NominalType,
           base.name == "Optional",
           let wrapped = optional.arguments.first
        {
            return typeText(of: wrapped) + "?"
        }
        return "value"
    }

    private func getLabelTarget(_ name: String) -> LabelTarget {
        if let existing = labelMap[name] {
            return existing
        }

        let block = buildBlock("label_\(name)")
        let target = LabelTarget(block: block)
        labelMap[name] = target
        return target
    }

    private func pushScope() {
        localVariableMap.append([:])
    }

    private func popScope() {
        localVariableMap.removeLast()
    }

    private func bindLocal(_ name: String, _ value: TIR.Value) {
        localVariableMap[localVariableMap.count - 1][name] = value
    }

    private func lookupLocal(_ name: String) -> TIR.Value? {
        for layer in localVariableMap.reversed() {
            if let value = layer[name] {
                return value
            }
        }
        return nil
    }

    private func lowerType(_ type: TrussType.TrussType?) -> TIRType.TIRType {
        type.map { gen.typeLower.lower($0) } ?? gen.registry.voidType()
    }
}

public extension TIR {
    class ObjectConstruction: Value {
        public let initializer: FunctionRef
        public let objectTy: Id.TIRTypeId
        public init(initializer: FunctionRef, objectTy: Id.TIRTypeId, functionTy: Id.TIRTypeId) {
            self.initializer = initializer
            self.objectTy = objectTy
            super.init(ty: functionTy, name: "")
        }
    }

    class ObjectBinding: Value {
        public let object: Value
        public let method: Value
        public init(object: Value, method: Value, ty: Id.TIRTypeId) {
            self.object = object
            self.method = method
            super.init(ty: ty, name: "")
        }
    }

    class PropertyBinding: Value {
        public let object: Value
        public let slot: Value?
        public let getter: Value?
        public let setter: Value?
        public let willSetter: Value?
        public let didSetter: Value?
        public init(
            object: Value,
            slot: Value?,
            getter: Value?,
            setter: Value?,
            willSetter: Value?,
            didSetter: Value?,
            ty: Id.TIRTypeId
        ) {
            self.object = object
            self.slot = slot
            self.getter = getter
            self.setter = setter
            self.willSetter = willSetter
            self.didSetter = didSetter
            super.init(ty: ty, name: "")
        }
    }

    class SubscriptBinding: Value {
        public let object: Value
        public let arguments: [Value]
        public let getter: Value
        public let setter: Value
        public init(
            object: Value,
            arguments: [Value],
            getter: Value,
            setter: Value,
            ty: Id.TIRTypeId
        ) {
            self.object = object
            self.arguments = arguments
            self.getter = getter
            self.setter = setter
            super.init(ty: ty, name: "")
        }
    }

    class EnumValueConstruction: Value {
        public let index: Int
        public let symbol: Symbol.CaseSymbol
        public init(
            ty: Id.TIRTypeId,
            index: Int,
            symbol: Symbol.CaseSymbol
        ) {
            self.index = index
            self.symbol = symbol
            super.init(ty: ty, name: "")
        }
    }
}

public extension TIR.Builder {
    @discardableResult
    func buildObjectConstruction(
        initializer: TIR.FunctionRef, objectTy: Id.TIRTypeId, functionTy: Id.TIRTypeId
    ) -> TIR.ObjectConstruction {
        TIR.ObjectConstruction(initializer: initializer, objectTy: objectTy, functionTy: functionTy)
    }

    @discardableResult
    func buildObjectBinding(object: TIR.Value, method: TIR.Value, ty: Id.TIRTypeId) -> TIR.ObjectBinding {
        TIR.ObjectBinding(object: object, method: method, ty: ty)
    }

    @discardableResult
    func buildPropertyBinding(
        object: TIR.Value,
        slot: TIR.Value?,
        getter: TIR.Value?,
        setter: TIR.Value?,
        willSetter: TIR.Value?,
        didSetter: TIR.Value?
    ) -> TIR.PropertyBinding {
        TIR.PropertyBinding(
            object: object,
            slot: slot,
            getter: getter,
            setter: setter,
            willSetter: willSetter,
            didSetter: didSetter,
            ty: registry.voidType().id
        )
    }

    @discardableResult
    func buildSubscriptBinding(
        object: TIR.Value,
        arguments: [TIR.Value],
        getter: TIR.Value,
        setter: TIR.Value,
    ) -> TIR.SubscriptBinding {
        TIR.SubscriptBinding(
            object: object,
            arguments: arguments,
            getter: getter,
            setter: setter,
            ty: registry.voidType().id
        )
    }

    @discardableResult
    func buildEnumValueConstruction(
        ty: Id.TIRTypeId,
        index: Int,
        symbol: Symbol.CaseSymbol
    ) -> TIR.EnumValueConstruction {
        TIR.EnumValueConstruction(
            ty: ty,
            index: index,
            symbol: symbol
        )
    }
}
