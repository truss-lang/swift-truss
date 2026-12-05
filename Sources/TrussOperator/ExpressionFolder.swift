import SwiftBetterDiagnostic
import SwiftGraph
import TrussCore

public final class ExpressionFolder: AST.Rewriter {
    private let context: Context
    private let table: OperatorTable
    private var modulePath: [String] = []

    private lazy var graph = PrecedenceGraphBuilder(table: table, context: context).build()
    private lazy var hasAcyclicPrecedenceGraph: Bool = isAcyclicPrecedenceGraph()
    private lazy var reachability: [ObjectIdentifier: Set<ObjectIdentifier>] =
        computeReachability()
    private var precedenceRanks: [ObjectIdentifier: Int] = [:]

    public init(context: Context, table: OperatorTable) {
        self.context = context
        self.table = table
    }

    @discardableResult
    public override func visitProgram(_ program: AST.Program, additional: Any? = nil) -> Any? {
        modulePath = []
        return super.visitProgram(program, additional: additional)
    }

    @discardableResult
    public override func visitModuleDecl(
        _ moduleDecl: AST.ModuleDecl, additional: Any? = nil
    ) -> Any? {
        modulePath.append(moduleDecl.name.value)
        let result = super.visitModuleDecl(moduleDecl, additional: additional)
        modulePath.removeLast()
        return result
    }

    @discardableResult
    public override func visitSequential(
        _ sequentialExpression: AST.Sequential, additional: Any? = nil
    ) -> Any? {
        if hasAcyclicPrecedenceGraph,
           let recovered = recoverGenericApplication(sequentialExpression)
        {
            return rewrite(recovered as AST.Expression)
        }
        let rewritten =
            super.visitSequential(sequentialExpression, additional: additional)
                as? AST.Sequential ?? sequentialExpression
        guard !rewritten.ops.isEmpty, hasAcyclicPrecedenceGraph else {
            return rewritten
        }
        if rewritten.ops.allSatisfy({ op in
            if case .Operator(.BitAnd) = op.kind {
                return true
            }
            return false
        }), rewritten.operands.allSatisfy({ isTypeSymbol(baseSymbol($0)) }) {
            return AST.ProtocolCompositionType(
                rewritten.operands, sourceRange: rewritten.sourceRange
            )
        }
        guard let folded = foldGeneric(rewritten) ?? fold(rewritten) else {
            return rewritten
        }
        return folded
    }

    private func recoverGenericApplication(
        _ sequence: AST.Sequential
    ) -> AST.Sequential? {
        guard sequence.genericApplicationGroupCloseIndex() == nil else {
            return nil
        }
        guard let firstOp = sequence.ops.first, case .Operator(.Less) = firstOp.kind else {
            return nil
        }
        for index in sequence.operands.indices.reversed() {
            guard let recovered = splitSwallowedGenericClosers(sequence.operands[index]),
                  let lastCloser = recovered.closers.last
            else {
                continue
            }
            var operands = sequence.operands
            operands[index] = recovered.carrier
            let insertIndex = min(index, sequence.ops.count)
            let ops =
                Array(sequence.ops[..<insertIndex]) + recovered.closers
                    + Array(sequence.ops[insertIndex...])
            let repaired = AST.Sequential(
                ops, operands,
                sourceRange: SourceRange(
                    start: sequence.sourceRange.start,
                    end: closingEnd(of: lastCloser, in: sequence)
                )
            )
            guard repaired.genericApplicationGroupCloseIndex() != nil else {
                continue
            }
            return repaired
        }
        return nil
    }

    private func splitSwallowedGenericClosers(
        _ expression: AST.Expression
    ) -> (carrier: AST.Expression, closers: [Token])? {
        if let closureType = expression as? AST.ClosureType,
           let recovered = splitSwallowedGenericClosers(closureType.returnType)
        {
            let carrier = AST.ClosureType(
                closureType.parameters, closureType.asyncToken, closureType.throwsClause,
                recovered.carrier,
                sourceRange: SourceRange(
                    start: closureType.sourceRange.start,
                    end: recovered.carrier.sourceRange.end
                )
            )
            return (carrier, recovered.closers)
        }
        if let functionType = expression as? AST.FunctionType,
           let recovered = splitSwallowedGenericClosers(functionType.returnType)
        {
            let carrier = AST.FunctionType(
                functionType.funcToken, functionType.parameters, functionType.asyncToken,
                functionType.throwsClause, recovered.carrier,
                sourceRange: SourceRange(
                    start: functionType.sourceRange.start,
                    end: recovered.carrier.sourceRange.end
                )
            )
            return (carrier, recovered.closers)
        }
        guard let sequential = expression as? AST.Sequential,
              sequential.operands.count == 1,
              let carrier = sequential.operands.first,
              !sequential.ops.isEmpty,
              sequential.ops.allSatisfy({ isGenericCloser($0) })
        else {
            return nil
        }
        return (carrier, sequential.ops)
    }

    private func isGenericCloser(_ token: Token) -> Bool {
        guard case let .Operator(kind?) = token.kind else {
            return false
        }
        return kind.genericCloseLevels != nil
    }

    private func foldGeneric(_ sequence: AST.Sequential) -> AST.Expression? {
        guard let extraction = extractGenericApplication(sequence) else {
            return nil
        }
        let (application, restOps, restOperands) = extraction
        if restOps.isEmpty, restOperands.isEmpty {
            return application
        }
        if restOps.allSatisfy({ op in
            if case .Operator(.BitAnd) = op.kind {
                return true
            }
            return false
        }), restOperands.allSatisfy({ isTypeSymbol(baseSymbol($0)) }) {
            return AST.ProtocolCompositionType(
                [application] + restOperands, sourceRange: sequence.sourceRange
            )
        }
        guard let folded = foldRest(
            sequence, head: application, ops: restOps, operands: restOperands
        )
        else {
            return sequence
        }
        return folded
    }

    private func fold(_ sequence: AST.Sequential) -> AST.Expression? {
        foldRest(sequence, head: nil, ops: sequence.ops, operands: sequence.operands)
    }

    private func foldRest(
        _ sequence: AST.Sequential, head initialHead: AST.Expression?,
        ops: [Token], operands: [AST.Expression]
    ) -> AST.Expression? {
        var opIndex = 0
        var operandIndex = 0
        var pendingPrefix: [Token] = []
        var head: AST.Expression? = initialHead
        var chainOperands: [AST.Expression] = []
        var chainOps: [Token] = []
        var awaitingOperand = initialHead == nil
        while opIndex < ops.count || operandIndex < operands.count {
            let opPosition = opIndex < ops.count ? ops[opIndex].pos.pos : Int.max
            let operandPosition =
                operandIndex < operands.count
                    ? operands[operandIndex].sourceRange.start.offset : Int.max
            if opPosition < operandPosition {
                let op = ops[opIndex]
                opIndex += 1
                if awaitingOperand {
                    let info = findOperator(op.value)
                    if info == nil {
                        context.emitError("unknown operator '\(op.value)'", at: op)
                    } else if !info!.kinds.contains(where: {
                        if case .Prefix = $0 {
                            true
                        } else {
                            false
                        }
                    }) {
                        context.emitError("operator '\(op.value)' is not prefix", at: op)
                    }
                    pendingPrefix.append(op)
                } else {
                    if case .Operator(.Not) = op.kind {
                        let wrapped = makeForceUnwrap(chainOperands.last ?? head!, op, in: sequence)
                        if chainOps.isEmpty {
                            head = wrapped
                        } else {
                            chainOperands[chainOperands.count - 1] = wrapped
                        }
                    } else {
                        let info = findOperator(op.value)
                        let isPrefix = info?.kinds.contains(where: {
                            if case .Prefix = $0 {
                                true
                            } else {
                                false
                            }
                        }) ?? false
                        let isInfix = info?.kinds.contains(where: {
                            if case .Infix = $0 {
                                true
                            } else {
                                false
                            }
                        }) ?? false
                        let isPostfix = info?.kinds.contains(where: {
                            if case .Postfix = $0 {
                                true
                            } else {
                                false
                            }
                        }) ?? false
                        if info == nil {
                            context.emitError("unknown operator '\(op.value)'", at: op)
                            startInfix(op, head: &head, chainOperands: &chainOperands, chainOps: &chainOps)
                            awaitingOperand = true
                        } else if isInfix, isPostfix {
                            if fixity(of: op) == .Postfix {
                                let wrapped = makePostfix(
                                    chainOperands.last ?? head!, op, in: sequence
                                )
                                if chainOps.isEmpty {
                                    head = wrapped
                                } else {
                                    chainOperands[chainOperands.count - 1] = wrapped
                                }
                            } else {
                                startInfix(
                                    op, head: &head, chainOperands: &chainOperands,
                                    chainOps: &chainOps
                                )
                                awaitingOperand = true
                            }
                        } else if isInfix {
                            if isPrefix, fixity(of: op) == .Prefix {
                                context.emitError(
                                    "unary operator '\(op.value)' cannot follow an expression",
                                    at: op
                                )
                            }
                            startInfix(
                                op, head: &head, chainOperands: &chainOperands,
                                chainOps: &chainOps
                            )
                            awaitingOperand = true
                        } else if isPostfix {
                            let wrapped = makePostfix(chainOperands.last ?? head!, op, in: sequence)
                            if chainOps.isEmpty {
                                head = wrapped
                            } else {
                                chainOperands[chainOperands.count - 1] = wrapped
                            }
                        } else {
                            context.emitError("operator '\(op.value)' is not infix", at: op)
                            startInfix(
                                op, head: &head, chainOperands: &chainOperands,
                                chainOps: &chainOps
                            )
                            awaitingOperand = true
                        }
                    }
                }
            } else {
                let operand = operands[operandIndex]
                operandIndex += 1
                var wrapped = operand
                for prefixToken in pendingPrefix.reversed() {
                    wrapped = makePrefix(prefixToken, wrapped, in: sequence)
                }
                pendingPrefix = []
                if awaitingOperand {
                    if chainOps.isEmpty {
                        head = wrapped
                    } else {
                        chainOperands.append(wrapped)
                    }
                } else {
                    chainOperands.append(wrapped)
                }
                awaitingOperand = false
            }
        }
        if chainOps.isEmpty {
            return head
        }
        guard chainOperands.count == chainOps.count + 1 else {
            return nil
        }
        return foldChain(chainOperands, chainOps, in: sequence)
    }

    private func startInfix(
        _ op: Token, head: inout AST.Expression?,
        chainOperands: inout [AST.Expression], chainOps: inout [Token]
    ) {
        if chainOps.isEmpty {
            chainOperands.append(head!)
            head = nil
        }
        chainOps.append(op)
    }

    private func foldChain(
        _ operands: [AST.Expression], _ ops: [Token], in sequence: AST.Sequential
    ) -> AST.Expression {
        var operandStack: [AST.Expression] = [operands[0]]
        var opStack: [Token] = []
        var groupStack: [PrecedenceGroupInfo?] = []
        var operandIndex = 1
        for op in ops {
            let opGroup = group(of: op)
            while !opStack.isEmpty {
                let top = opStack.last!
                let topGroup = groupStack.last!
                if let topGroup, let opGroup,
                   !shouldReduce(top, topGroup, against: op, opGroup)
                {
                    break
                }
                let rhs = operandStack.removeLast()
                let lhs = operandStack.removeLast()
                opStack.removeLast()
                groupStack.removeLast()
                operandStack.append(makeBinary(lhs, top, rhs, in: sequence))
            }
            opStack.append(op)
            groupStack.append(opGroup)
            if operandIndex < operands.count {
                operandStack.append(operands[operandIndex])
                operandIndex += 1
            }
        }
        while !opStack.isEmpty {
            let rhs = operandStack.removeLast()
            let lhs = operandStack.removeLast()
            let top = opStack.removeLast()
            groupStack.removeLast()
            operandStack.append(makeBinary(lhs, top, rhs, in: sequence))
        }
        return operandStack[0]
    }

    private func shouldReduce(
        _ top: Token, _ topGroup: PrecedenceGroupInfo,
        against op: Token, _ opGroup: PrecedenceGroupInfo
    ) -> Bool {
        if topGroup === opGroup {
            if topGroup.assignment {
                return false
            }
            switch topGroup.associativity {
            case .Left:
                return true
            case .Right:
                return false
            case .None:
                context.emitError("operator '\(top.value)' is non-associative", at: top)
                return true
            }
        }
        if reachable(topGroup, opGroup) {
            return true
        }
        if reachable(opGroup, topGroup) {
            return false
        }
        context.emitError(
            "adjacent operators are in unrelated precedence groups "
                + "'\(topGroup.name.value)' and '\(opGroup.name.value)'",
            at: top
        )
        return true
    }

    private func group(of op: Token) -> PrecedenceGroupInfo? {
        guard let info = findOperator(op.value) else {
            return nil
        }
        if let resolved = info.resolvedGroup {
            return resolved
        }
        if info.group != nil {
            return nil
        }
        guard info.kinds.contains(where: { if case .Infix = $0 {
            true
        } else {
            false
        } }) else {
            return nil
        }
        context.emitError("infix operator '\(op.value)' has no precedence group", at: op)
        return nil
    }

    private func findOperator(_ name: String) -> OperatorInfo? {
        var chain = modulePath
        while !chain.isEmpty {
            if let op = table.modules[chain.joined(separator: ".")]?.operators[name] {
                return op
            }
            chain.removeLast()
        }
        return table.root.operators[name]
    }

    private func makeBinary(
        _ left: AST.Expression, _ op: Token, _ right: AST.Expression,
        in sequence: AST.Sequential
    ) -> AST.Binary {
        let group = group(of: op)
        let binary = AST.Binary(
            left, right, op,
            isAssignment: isAssignmentOperator(op.value) || (group?.assignment ?? false),
            sourceRange: SourceRange(start: left.sourceRange.start, end: right.sourceRange.end)
        )
        if let group {
            binary.precedence = AST.OperatorPrecedence(
                rank: precedenceRank(of: group), associativity: group.associativity
            )
        }
        return binary
    }

    private func precedenceRank(of group: PrecedenceGroupInfo) -> Int {
        let key = ObjectIdentifier(group)
        if let cached = precedenceRanks[key] {
            return cached
        }
        precedenceRanks[key] = 0
        var rank = 0
        for edge in graph.edgesForVertex(group) ?? [] {
            rank = max(rank, precedenceRank(of: graph.vertices[edge.v]) + 1)
        }
        precedenceRanks[key] = rank
        return rank
    }

    private func makePrefix(
        _ op: Token, _ expr: AST.Expression, in sequence: AST.Sequential
    ) -> AST.Prefix {
        AST.Prefix(
            op, expr,
            sourceRange: SourceRange(
                start: location(of: op, in: sequence), end: expr.sourceRange.end
            )
        )
    }

    private func makeForceUnwrap(
        _ expr: AST.Expression, _ op: Token, in sequence: AST.Sequential
    ) -> AST.ForceUnwrap {
        AST.ForceUnwrap(
            expr, op,
            sourceRange: SourceRange(
                start: expr.sourceRange.start, end: location(of: op, in: sequence)
            )
        )
    }

    private func makePostfix(
        _ expr: AST.Expression, _ op: Token, in sequence: AST.Sequential
    ) -> AST.Postfix {
        AST.Postfix(
            expr, op,
            sourceRange: SourceRange(
                start: expr.sourceRange.start, end: location(of: op, in: sequence)
            )
        )
    }

    private func location(of token: Token, in sequence: AST.Sequential) -> SourceLocation {
        SourceLocation(
            buffer: sequence.sourceRange.start.buffer, offset: token.pos.pos,
            line: token.pos.line, column: token.pos.col
        )
    }

    private enum Fixity {
        case Prefix
        case Postfix
        case Infix
    }

    private static let operatorWhitespace: Set<Character> = [" ", "\r", "\n", "\t"]
    private static let leftBoundaryCharacters: Set<Character> = ["(", "[", "{", ",", ";", ":"]
    private static let rightBoundaryCharacters: Set<Character> = [")", "]", "}", ",", ";", ":"]
    private static let nonAssignmentOperators: Set<String> = [
        "==", "!=", "<=", ">=", "===", "!==", "~=",
    ]

    private var sourceCharacterCache: [Id.SourceId: [Character]] = [:]

    private func fixity(of token: Token) -> Fixity {
        guard let characters = sourceCharacters(for: token) else {
            return .Infix
        }
        let leftBound = isLeftBound(at: token.pos.pos, in: characters)
        let rightBound = isRightBound(
            at: token.pos.pos + token.pos.len, in: characters, isLeftBound: leftBound
        )
        if leftBound == rightBound {
            return .Infix
        }
        return leftBound ? .Postfix : .Prefix
    }

    private func sourceCharacters(for token: Token) -> [Character]? {
        if let cached = sourceCharacterCache[token.id] {
            return cached
        }
        guard let source = context.sourceTable[token.id] else {
            return nil
        }
        let characters = Array(source.content)
        sourceCharacterCache[token.id] = characters
        return characters
    }

    private func isLeftBound(at index: Int, in characters: [Character]) -> Bool {
        guard index > 0 else {
            return false
        }
        let previous = characters[index - 1]
        if Self.operatorWhitespace.contains(previous)
            || Self.leftBoundaryCharacters.contains(previous)
        {
            return false
        }
        if previous == "/", index >= 2, characters[index - 2] == "*" {
            return false
        }
        return true
    }

    private func isRightBound(
        at index: Int, in characters: [Character], isLeftBound: Bool
    ) -> Bool {
        guard index < characters.count else {
            return false
        }
        let next = characters[index]
        if next.isWhitespace || Self.rightBoundaryCharacters.contains(next) {
            return false
        }
        switch next {
        case "/" where index + 1 < characters.count
            && (characters[index + 1] == "/" || characters[index + 1] == "*"):
            return false
        case ".":
            return !isLeftBound
        default:
            return true
        }
    }

    private func isAssignmentOperator(_ name: String) -> Bool {
        name.hasSuffix("=") && !Self.nonAssignmentOperators.contains(name)
    }

    private func isAcyclicPrecedenceGraph() -> Bool {
        var inDegree: [ObjectIdentifier: Int] = [:]
        for vertex in graph.vertices {
            inDegree[ObjectIdentifier(vertex)] = 0
        }
        for vertex in graph.vertices {
            for edge in graph.edgesForVertex(vertex) ?? [] {
                let target = ObjectIdentifier(graph.vertices[edge.v])
                inDegree[target] = inDegree[target]! + 1
            }
        }
        var queue = graph.vertices.filter { inDegree[ObjectIdentifier($0)] == 0 }
        var visitedCount = 0
        while !queue.isEmpty {
            let vertex = queue.removeFirst()
            visitedCount += 1
            for edge in graph.edgesForVertex(vertex) ?? [] {
                let target = ObjectIdentifier(graph.vertices[edge.v])
                inDegree[target] = inDegree[target]! - 1
                if inDegree[target]! == 0 {
                    queue.append(graph.vertices[edge.v])
                }
            }
        }
        return visitedCount == graph.vertexCount
    }

    private func computeReachability() -> [ObjectIdentifier: Set<ObjectIdentifier>] {
        var result: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]
        for vertex in graph.vertices {
            var reachable: Set<ObjectIdentifier> = []
            var stack = [vertex]
            while let current = stack.popLast() {
                for edge in graph.edgesForVertex(current) ?? [] {
                    let target = graph.vertices[edge.v]
                    if reachable.insert(ObjectIdentifier(target)).inserted {
                        stack.append(target)
                    }
                }
            }
            result[ObjectIdentifier(vertex)] = reachable
        }
        return result
    }

    private func reachable(_ from: PrecedenceGroupInfo, _ to: PrecedenceGroupInfo) -> Bool {
        reachability[ObjectIdentifier(from)]?.contains(ObjectIdentifier(to)) ?? false
    }

    private struct GenericLevel {
        var base: AST.Expression
        var args: [AST.Expression] = []
        var current: AST.Expression? = nil
    }

    private func extractGenericApplication(
        _ sequence: AST.Sequential
    ) -> (AST.GenericApplication, [Token], [AST.Expression])? {
        guard let closeIndex = sequence.genericApplicationGroupCloseIndex() else {
            return nil
        }
        let operands = sequence.operands
        let ops = sequence.ops
        guard operands.count >= 2 else {
            return nil
        }
        let base = baseSymbol(operands[0])
        let functionBase =
            (operands[0] as? AST.Variable)?.overloads != nil
                || (operands[0] as? AST.MemberAccess)?.overloads != nil
        guard isTypeSymbol(base) || functionBase else {
            return nil
        }

        var stack: [GenericLevel] = [GenericLevel(base: operands[0])]
        var operandIndex = 1
        var opIndex = 1
        var extraGtCount = 0
        var assignRemainder = false
        var lastApplication: AST.GenericApplication? = nil

        while opIndex <= closeIndex {
            let op = ops[opIndex]
            switch op.kind {
            case .Operator(.Less):
                guard operandIndex < operands.count else {
                    return nil
                }
                stack.append(GenericLevel(base: operands[operandIndex]))
                operandIndex += 1
            case .Separator(.Comma):
                if let current = stack[stack.count - 1].current {
                    stack[stack.count - 1].args.append(current)
                    stack[stack.count - 1].current = nil
                } else {
                    guard operandIndex < operands.count else {
                        return nil
                    }
                    stack[stack.count - 1].args.append(operands[operandIndex])
                    operandIndex += 1
                }
            case let .Operator(kind?):
                guard let levels = kind.genericCloseLevels else {
                    return nil
                }
                if operandIndex < operands.count {
                    stack[stack.count - 1].current = operands[operandIndex]
                    operandIndex += 1
                }
                var closedCount = 0
                while closedCount < levels {
                    if stack.isEmpty {
                        extraGtCount += 1
                        closedCount += 1
                        continue
                    }
                    if let current = stack[stack.count - 1].current {
                        stack[stack.count - 1].args.append(current)
                        stack[stack.count - 1].current = nil
                    }
                    let level = stack.removeLast()
                    let application = AST.GenericApplication(
                        level.base, level.args,
                        sourceRange: SourceRange(
                            start: level.base.sourceRange.start,
                            end: closingEnd(of: op, in: sequence)
                        )
                    )
                    if !stack.isEmpty {
                        stack[stack.count - 1].current = application
                    } else {
                        lastApplication = application
                    }
                    closedCount += 1
                }
                if kind == .GreaterEqual || kind == .RightShiftAssign
                    || kind == .RightShiftLogicalAssign
                {
                    assignRemainder = true
                }
            default:
                return nil
            }
            opIndex += 1
        }
        guard let application = lastApplication else {
            return nil
        }

        var remainderOps: [Token] = []
        if extraGtCount > 0 || assignRemainder {
            let closer = ops[closeIndex]
            for _ in 0 ..< extraGtCount {
                remainderOps.append(
                    Token(
                        value: ">", kind: .Operator(.Greater),
                        pos: Position(
                            pos: closer.pos.pos, line: closer.pos.line,
                            col: closer.pos.col, len: 1
                        ),
                        id: closer.id
                    )
                )
            }
            if assignRemainder {
                remainderOps.append(
                    Token(
                        value: "=", kind: .Operator(.Assign),
                        pos: Position(
                            pos: closer.pos.pos, line: closer.pos.line,
                            col: closer.pos.col, len: 1
                        ),
                        id: closer.id
                    )
                )
            }
        }
        remainderOps += ops[(closeIndex + 1)...]
        let remainingOperands = Array(operands[operandIndex...])
        return (application, remainderOps, remainingOperands)
    }

    private func closingEnd(
        of token: Token, in sequence: AST.Sequential
    ) -> SourceLocation {
        SourceLocation(
            buffer: sequence.sourceRange.start.buffer,
            offset: token.pos.pos + token.pos.len,
            line: token.pos.line,
            column: token.pos.col + token.pos.len
        )
    }

    private func baseSymbol(_ expression: AST.Expression) -> Symbol.Symbol? {
        if let variable = expression as? AST.Variable {
            return variable.symbol
        }
        if let memberAccess = expression as? AST.MemberAccess {
            return memberAccess.symbol
        }
        if let selfExpression = expression as? AST.SelfExpression {
            return selfExpression.symbol
        }
        if let superExpression = expression as? AST.SuperExpression {
            return superExpression.symbol
        }
        if let generic = expression as? AST.GenericApplication {
            return baseSymbol(generic.base)
        }
        if let sequential = expression as? AST.Sequential,
           sequential.genericApplicationGroupCloseIndex() != nil,
           let base = sequential.operands.first
        {
            return baseSymbol(base)
        }
        return nil
    }

    private func isTypeSymbol(_ symbol: Symbol.Symbol?) -> Bool {
        guard let symbol else {
            return false
        }
        return symbol is Symbol.NominalTypeSymbol
            || symbol is Symbol.TypeAliasSymbol
            || symbol is Symbol.GenericParamSymbol
            || symbol is Symbol.AssociatedTypeSymbol
    }
}
