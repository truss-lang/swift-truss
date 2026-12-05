import SwiftBetterDiagnostic

public struct Position: Hashable, Equatable {
    public let pos: Int
    public let line: Int
    public let col: Int
    public let len: Int
    public init(pos: Int, line: Int, col: Int, len: Int) {
        self.pos = pos
        self.line = line
        self.col = col
        self.len = len
    }
}

public enum KeywordKind: CaseIterable, Sendable {
    case Open
    case Public
    case Protected
    case PackagePrivate
    case Internal
    case FilePrivate
    case Private
    case Abstract
    case Final
    case Mutating
    case Nonmutating
    case Convenience
    case Override
    case Static
    case Lazy
    case Weak
    case Unowned
    case Indirect
    case Isolated
    case Import
    case TypeAlias
    case Module
    case PrecedenceGroup
    case Operator
    case Infix
    case Prefix
    case Postfix
    case Extern
    case Struct
    case Class
    case Enum
    case Case
    case Actor
    case ProtocolKw
    case AssociatedType
    case Extension
    case Init
    case Deinit
    case Subscript
    case SelfKw
    case SelfTypeKw
    case SuperKw
    case Each
    case Func
    case Return
    case Let
    case Var
    case IVar
    case Guard
    case Where
    case If
    case Else
    case While
    case For
    case Loop
    case Repeat
    case Break
    case Continue
    case Goto
    case Throw
    case Throws
    case Do
    case Try
    case Catch
    case Finally
    case Defer
    case Match
    case As
    case Is
    case Async
    case Await
    case AnyKw
    case SomeKw
    case Asm
    case Sizeof
    case Theorem
    case Lemma
    case Axiom
    public var code: String {
        switch self {
        case .Open: "open"
        case .Public: "public"
        case .Protected: "protected"
        case .PackagePrivate: "packageprivate"
        case .Internal: "internal"
        case .FilePrivate: "fileprivate"
        case .Private: "private"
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
        case .Import: "import"
        case .TypeAlias: "typealias"
        case .Module: "module"
        case .PrecedenceGroup: "precedencegroup"
        case .Operator: "operator"
        case .Infix: "infix"
        case .Prefix: "prefix"
        case .Postfix: "postfix"
        case .Extern: "extern"
        case .Struct: "struct"
        case .Class: "class"
        case .Enum: "enum"
        case .Case: "case"
        case .Actor: "actor"
        case .ProtocolKw: "protocol"
        case .AssociatedType: "associatedtype"
        case .Extension: "extension"
        case .Init: "init"
        case .Deinit: "deinit"
        case .Subscript: "subscript"
        case .SelfKw: "self"
        case .SelfTypeKw: "Self"
        case .SuperKw: "super"
        case .Each: "each"
        case .Func: "func"
        case .Return: "return"
        case .Let: "let"
        case .Var: "var"
        case .IVar: "ivar"
        case .Guard: "guard"
        case .Where: "where"
        case .If: "if"
        case .Else: "else"
        case .While: "while"
        case .For: "for"
        case .Loop: "loop"
        case .Repeat: "repeat"
        case .Break: "break"
        case .Continue: "continue"
        case .Goto: "goto"
        case .Throw: "throw"
        case .Throws: "throws"
        case .Do: "do"
        case .Try: "try"
        case .Catch: "catch"
        case .Finally: "finally"
        case .Defer: "defer"
        case .Match: "match"
        case .As: "as"
        case .Is: "is"
        case .Async: "async"
        case .Await: "await"
        case .AnyKw: "any"
        case .SomeKw: "some"
        case .Asm: "asm"
        case .Sizeof: "sizeof"
        case .Theorem: "theorem"
        case .Lemma: "lemma"
        case .Axiom: "axiom"
        }
    }
}

public enum ContextualKeyword: CaseIterable, Sendable {
    case In
    case Get
    case Set
    case WillSet
    case DidSet
    case Requires
    case Ensures
    case Invariant
    case Decreases
    case Forall
    case Exists
    case By
    case Result
    case Old
    public var code: String {
        switch self {
        case .In: "in"
        case .Get: "get"
        case .Set: "set"
        case .WillSet: "willSet"
        case .DidSet: "didSet"
        case .Requires: "requires"
        case .Ensures: "ensures"
        case .Invariant: "invariant"
        case .Decreases: "decreases"
        case .Forall: "forall"
        case .Exists: "exists"
        case .By: "by"
        case .Result: "result"
        case .Old: "old"
        }
    }
}

public enum SeparatorKind: Sendable {
    case OpenParen // (
    case CloseParen // )
    case OpenBracket // [
    case CloseBracket // ]
    case OpenBrace // {
    case CloseBrace // }
    case SemiColon // ;
    case Comma // ,
    case Colon // :
    case Sharp // #
    case Arrow // ->
    case RightArrow // =>
}

public enum OperatorKind: Sendable {
    case Dollar // $
    case At // @
    case QuestionMark // ?
    case Dot // .
    case LeftShift // <<
    case RightShift // >>
    case RightShiftLogical // >>>
    case BitNot // ~
    case BitAnd // &
    case BitOr // |
    case BitXor // ^

    case Not // !
    case NotNot // !!
    case And // &&
    case Or // ||

    case Assign // =
    case MultiplyAssign // *=
    case DivideAssign // /=
    case ModulusAssign // %=
    case PlusAssign // +=
    case MinusAssign // -=
    case LeftShiftAssign // <<=
    case RightShiftAssign // >>=
    case RightShiftLogicalAssign // >>>=
    case BitAndAssign // &=
    case BitXorAssign // ^=
    case BitOrAssign // |=

    case Inc // ++
    case Dec // --

    case Plus // +
    case Minus // -
    case Multiply // *
    case Divide // /
    case Modulus // %

    case Equal // ==
    case NotEqual // !=
    case Greater // >
    case GreaterEqual // >=
    case Less // <
    case LessEqual // <=
    case Identical // ===
    case NotIdentical // !==

    case QuestionMarkDot // ?.
    case Elvis // ?:

    case Backslash // \

    case DotDot // ..
    case DotDotLess // ..<
    case DotDotDot // ...
}

public enum TokenKind: Hashable, Equatable {
    case Identifier(ContextualKeyword?)
    case Keyword(KeywordKind)
    case Separator(SeparatorKind)
    case Operator(OperatorKind?)
    case IntegerLiteral(Int128)
    case FloatLiteral(Double)
    case StringLiteral
    case CharLiteral(Character)
    case BooleanLiteral(Bool)
    case NullLiteral
    case NullptrLiteral
    case Unknown

    public var isIdentifier: Bool {
        if case .Identifier = self {
            return true
        }
        return false
    }

    public var contextualKeyword: ContextualKeyword? {
        if case let .Identifier(keyword) = self {
            return keyword
        }
        return nil
    }
}

public struct MacroExpansionSite: Hashable, Equatable {
    public let name: String
    public let definitionPosition: Position
    public let definitionSourceId: Id.SourceId
    public init(
        name: String, definitionPosition: Position, definitionSourceId: Id.SourceId
    ) {
        self.name = name
        self.definitionPosition = definitionPosition
        self.definitionSourceId = definitionSourceId
    }
}

public final class Token: Hashable, Equatable {
    public let value: String
    public let kind: TokenKind
    public let pos: Position
    public let id: Id.SourceId
    public let isUnterminated: Bool
    public let isRaw: Bool
    public let expansion: [MacroExpansionSite]?
    public init(
        value: String, kind: TokenKind, pos: Position, id: Id.SourceId,
        isUnterminated: Bool = false, isRaw: Bool = false,
        expansion: [MacroExpansionSite]? = nil
    ) {
        self.value = value
        self.kind = kind
        self.pos = pos
        self.id = id
        self.isUnterminated = isUnterminated
        self.isRaw = isRaw
        self.expansion = expansion
    }

    public static func == (_ lhs: Token, _ rhs: Token) -> Bool {
        lhs.value == rhs.value && lhs.kind == rhs.kind && lhs.pos == rhs.pos
            && lhs.id == rhs.id && lhs.isUnterminated == rhs.isUnterminated
            && lhs.isRaw == rhs.isRaw
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(value)
        hasher.combine(kind)
        hasher.combine(pos)
        hasher.combine(id)
        hasher.combine(isUnterminated)
        hasher.combine(isRaw)
    }
}

public extension Token {
    func expansionNotes(in context: Context) -> [Diagnostic] {
        guard let chain = expansion, !chain.isEmpty else {
            return []
        }
        return chain.compactMap { site in
            guard let source = context.sourceTable[site.definitionSourceId] else {
                return nil
            }
            let buffer = source.stringSourceBuffer
            let position = site.definitionPosition
            let start = SourceLocation(
                buffer: buffer, offset: position.pos, line: position.line, column: position.col
            )
            let end = SourceLocation(
                buffer: buffer, offset: position.pos + position.len, line: position.line,
                column: position.col + position.len
            )
            return Diagnostic(
                severity: .note, message: "in expansion of macro '\(site.name)'",
                range: SourceRange(start: start, end: end)
            )
        }
    }
}

public class CharStream: IteratorProtocol {
    private let chars: [Character]
    public let id: Id.SourceId
    public var pos: Int
    public var line: Int
    public var col: Int
    public init(content: String, id: Id.SourceId) {
        chars = Array(content)
        self.id = id
        pos = 0
        line = 1
        col = 1
    }

    public var isEmpty: Bool {
        pos >= chars.count
    }

    public var count: Int {
        chars.count
    }

    public var peek: Character? {
        if pos < chars.count {
            chars[pos]
        } else {
            nil
        }
    }

    public var peek2: Character? {
        if pos + 1 < chars.count {
            chars[pos + 1]
        } else {
            nil
        }
    }

    public var peek3: Character? {
        if pos + 2 < chars.count {
            chars[pos + 2]
        } else {
            nil
        }
    }

    public var peek4: Character? {
        if pos + 3 < chars.count {
            chars[pos + 3]
        } else {
            nil
        }
    }

    public func next() -> Character? {
        if pos < chars.count {
            let c = chars[pos]
            pos += 1
            if c == "\n" {
                line += 1
                col = 1
            } else {
                col += 1
            }
            return c
        } else {
            return nil
        }
    }

    public var currentPosition: Position {
        Position(pos: pos, line: line, col: col, len: 1)
    }

    public func incrementPosition() {
        let c = peek
        pos += 1
        if c == "\n" {
            line += 1
            col = 1
        } else {
            col += 1
        }
    }
}

public extension Token {
    func sourceRange(in buffer: SourceBuffer) -> SourceRange {
        let start = SourceLocation(
            buffer: buffer, offset: pos.pos, line: pos.line, column: pos.col
        )
        var endLine = pos.line
        var endCol = pos.col
        for ch in value {
            if ch == "\n" {
                endLine += 1
                endCol = 1
            } else {
                endCol += 1
            }
        }
        let end = SourceLocation(
            buffer: buffer, offset: pos.pos + pos.len, line: endLine, column: endCol
        )
        return SourceRange(start: start, end: end)
    }
}

public extension SourceRange {
    init(from startToken: Token, to endToken: Token, in buffer: SourceBuffer) {
        self.init(
            start: SourceLocation(
                buffer: buffer, offset: startToken.pos.pos, line: startToken.pos.line,
                column: startToken.pos.col
            ),
            end: endToken.sourceRange(in: buffer).end
        )
    }
}
