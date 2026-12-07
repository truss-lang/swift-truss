import Foundation

public struct ModuleInterfaceDumper {
    public init() {}

    public func dump(_ interface: ModuleInterface) -> String {
        var out = "module \(interface.name) {\n"
        dumpScope(interface.root, into: &out, indent: 1)
        out += "}\n"
        return out
    }

    private func dumpScope(_ scope: InterfaceScope, into out: inout String, indent: Int) {
        let pad = String(repeating: "    ", count: indent)
        for m in scope.modules.sorted(by: { $0.name < $1.name }) {
            out += "\(pad)module \(m.name) {\n"
            dumpScope(m.scope, into: &out, indent: indent + 1)
            out += "\(pad)}\n"
        }
        for t in scope.types {
            switch t {
            case let .Nominal(n):
                out += "\(pad)\(kindName(n.kind)) \(n.name)"
                if !n.conformances.isEmpty {
                    out += ": \(n.conformances.joined(separator: ", "))"
                }
                if let sup = n.superclass {
                    out += " : \(sup)"
                }
                out += " {\n"
                for c in n.cases {
                    let assoc = c.associatedTypes.isEmpty
                        ? ""
                        : "(\(c.associatedTypes.map(typeText).joined(separator: ", ")))"
                    out += "\(pad)    case \(c.name)\(assoc)\n"
                }
                dumpScope(n.scope, into: &out, indent: indent + 1)
                out += "\(pad)}\n"
            case let .TypeAlias(a):
                out += "\(pad)typealias \(a.name)"
                if let tgt = a.target {
                    out += " = \(typeText(tgt))"
                }
                out += "\n"
            case let .AssociatedType(s): out += "\(pad)associatedtype \(s.name)\n"
            case let .Builtin(s): out += "\(pad)builtin \(s.name)\n"
            case let .GenericParam(s): out += "\(pad)generic \(s.name)\n"
            }
        }
        for v in scope.values {
            switch v {
            case let .Function(f):
                let head = functionHead(f)
                if let ft = f.functionType {
                    out += "\(pad)\(head)\(typeText(ft))\n"
                } else {
                    out += "\(pad)\(head)\(signatureText(f))\n"
                }
            case let .Variable(x):
                out += "\(pad)var \(x.name)"
                if let ty = x.type {
                    out += ": \(typeText(ty))"
                }
                if !x.accessors.isEmpty {
                    let names = x.accessors.sorted { $0.rawValue < $1.rawValue }
                        .map(accessorName).joined(separator: " ")
                    out += " { \(names) }"
                }
                out += "\n"
            }
        }
    }

    private func accessorName(_ kind: InterfaceAccessorKind) -> String {
        switch kind {
        case .Get: "get"
        case .Set: "set"
        case .WillSet: "willSet"
        case .DidSet: "didSet"
        }
    }

    private func kindName(_ k: InterfaceNominalKind) -> String {
        switch k {
        case .StructType: "struct"
        case .ClassType: "class"
        case .EnumType: "enum"
        case .ProtocolType: "protocol"
        case .ActorType: "actor"
        }
    }

    private func functionHead(_ f: InterfaceFunction) -> String {
        switch f.kind {
        case .Function: "func \(f.name)"
        case .Method: "method \(f.name)"
        case .StaticMethod: "static func \(f.name)"
        case .Initializer: "init"
        case .Deinitializer: "deinit"
        }
    }

    private func signatureText(_ f: InterfaceFunction) -> String {
        let parts = f.labels.enumerated().map { i, label in
            var p = label ?? "_"
            if i < f.hasDefaults.count, f.hasDefaults[i] {
                p += " = _default"
            }
            return p
        }
        return "(\(parts.joined(separator: ", ")))"
    }

    public func typeText(_ ref: InterfaceTypeRef) -> String {
        switch ref {
        case .Void: "Void"
        case .Never: "Never"
        case .Error: "Error"
        case let .Builtin(n): n
        case let .Nominal(n, args):
            args.isEmpty ? n : "\(n)<\(args.map(typeText).joined(separator: ", "))>"
        case let .Pointer(p, nn): nn ? "&\(typeText(p))" : "&mut \(typeText(p))"
        case let .Tuple(els):
            "(\(els.map { ($0.label.map { "\($0): " } ?? "") + typeText($0.type) }.joined(separator: ", ")))"
        case let .Function(f):
            callableText(parameters: f.parameters, isVariadic: f.isVariadic, returnType: f.returnType)
        case let .Closure(c):
            callableText(parameters: c.parameters, isVariadic: c.isVariadic, returnType: c.returnType)
        case let .Composition(m): m.map(typeText).joined(separator: " & ")
        case let .Variadic(b): "\(typeText(b))..."
        case let .GenericParam(n): n
        case let .TypeVariable(i): "T\(i)"
        case let .Application(base, args):
            "\(typeText(base))<\(args.map(typeText).joined(separator: ", "))>"
        case let .Sort(level): "Sort(\(levelText(level)))"
        case let .Pi(name, domain, codomain):
            "(\(name ?? "_"): \(typeText(domain))) -> \(typeText(codomain))"
        case let .Sigma(name, domain, codomain):
            "(\(name ?? "_"): \(typeText(domain))) * \(typeText(codomain))"
        case let .BoundVariable(index): "_\(index)"
        case let .Lambda(name, body): "fun \(name ?? "_") => \(typeText(body))"
        case let .Literal(literal): literalText(literal)
        case let .Constant(symbol): symbol.map { "#\($0)" } ?? "#_"
        }
    }

    private func levelText(_ level: InterfaceLevel) -> String {
        switch level {
        case .Zero: "0"
        case let .Succ(inner): "succ(\(levelText(inner)))"
        case let .Max(lhs, rhs): "max(\(levelText(lhs)), \(levelText(rhs)))"
        case let .IMax(lhs, rhs): "imax(\(levelText(lhs)), \(levelText(rhs)))"
        case let .Param(name, _): name ?? "_"
        case let .Meta(id): "?\(id)"
        }
    }

    private func literalText(_ literal: InterfaceLiteral) -> String {
        switch literal {
        case let .Int(value): "\(value)"
        case let .Bool(value): value ? "true" : "false"
        case let .Char(value): "'\(UnicodeScalar(value).map(String.init) ?? "_")'"
        case let .Float(value): "\(Double(bitPattern: value))"
        case let .String(value): "\"\(value)\""
        }
    }

    private func callableText(
        parameters: [InterfaceTupleElement], isVariadic: Bool, returnType: InterfaceTypeRef
    ) -> String {
        let parts = parameters.enumerated().map { index, parameter -> String in
            var text = typeText(parameter.type)
            if isVariadic, index == parameters.count - 1 {
                text += "..."
            }
            return text
        }
        return "(" + parts.joined(separator: ", ") + ") -> " + typeText(returnType)
    }
}
