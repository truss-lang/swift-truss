import TrussCore

final class TypeLower {
    private let context: Context
    private var nominalInProgress: [Id.ASTTypeId: TIRType.NominalType] = [:]
    private var storedProperties: [Id.ASTTypeId: [StoredProperty]] = [:]
    private var enumCases: [Id.ASTTypeId: [(name: String, types: [TrussType.TrussType])]] = [:]
    private var fieldIndexBySymbol: [ObjectIdentifier: Int] = [:]
    private var optionalEnums: [Id.TIRTypeId: TIRType.EnumType] = [:]
    private var metadataByType: [Id.TIRTypeId: Id.TIRMetadataId] = [:]
    private var protocolBySymbol: [Id.SymbolId: Id.TIRProtocolId] = [:]
    private var protocolSymbols: [Id.TIRProtocolId: Symbol.NominalTypeSymbol] = [:]
    private let mangler: Mangler
    private var modulePath: [Symbol.ModuleSymbol] = []
    private unowned let registry: TIR.Registry

    init(context: Context, mangler: Mangler, registry: TIR.Registry) {
        self.context = context
        self.mangler = mangler
        self.registry = registry
    }

    func setStoredProperties(_ stored: [Id.ASTTypeId: [StoredProperty]]) {
        storedProperties = stored
    }

    func setEnumCases(_ cases: [Id.ASTTypeId: [(name: String, types: [TrussType.TrussType])]]) {
        enumCases = cases
    }

    func setModulePath(_ path: [Symbol.ModuleSymbol]) {
        modulePath = path
    }

    func protocolId(for type: TrussType.ProtocolType) -> Id.TIRProtocolId {
        if let symbol = type.symbol, let existing = protocolBySymbol[symbol.id] {
            return existing
        }
        let name = mangler.nominalPath(type, modulePath: modulePath)
        let record = registry.addProtocol(name: name)
        protocolSymbols[record.id] = type.symbol
        if let symbol = type.symbol {
            protocolBySymbol[symbol.id] = record.id
        }
        fillProtocolRequirements(record, type: type)
        return record.id
    }

    func protocolSymbol(_ id: Id.TIRProtocolId) -> Symbol.ProtocolSymbol? {
        protocolSymbols[id] as? Symbol.ProtocolSymbol
    }

    private func fillProtocolRequirements(
        _ record: TIR.ProtocolRecord, type: TrussType.ProtocolType
    ) {
        guard let symbol = type.symbol as? Symbol.ProtocolSymbol else {
            return
        }
        var names: [String] = []
        var visited: Set<Id.SymbolId> = []
        collectRequirementNames(of: symbol, into: &names, visited: &visited)
        record.requirements = names
    }

    private func collectRequirementNames(
        of symbol: Symbol.ProtocolSymbol, into names: inout [String], visited: inout Set<Id.SymbolId>
    ) {
        guard visited.insert(symbol.id).inserted else {
            return
        }
        for (name, entries) in symbol.scope.values.sorted(by: { $0.key < $1.key }) {
            for entry in entries {
                if entry is Symbol.FunctionSymbol || entry is Symbol.VariableSymbol {
                    if !names.contains(name) {
                        names.append(name)
                    }
                }
            }
        }
        for inherited in symbol.conformances {
            collectRequirementNames(of: inherited, into: &names, visited: &visited)
        }
    }

    func existentialType(protocolIds: [Id.TIRProtocolId]) -> TIRType.ExistentialType {
        let distinct = Array(Set(protocolIds)).sorted { $0.id < $1.id }
        let name = distinct.isEmpty
            ? "$tany"
            : "$tany" + distinct.map { String($0.id) }.joined()
        return registry.existentialType(protocols: distinct, name: name)
    }

    private func collectProtocolIds(
        of type: TrussType.TrussType, into ids: inout [Id.TIRProtocolId], seen: inout Set<Id.ASTTypeId>
    ) {
        if let protocolType = type as? TrussType.ProtocolType {
            if seen.insert(protocolType.id).inserted {
                ids.append(protocolId(for: protocolType))
            }
            return
        }
        if let composition = type as? TrussType.CompositionType {
            for member in composition.members {
                collectProtocolIds(of: member, into: &ids, seen: &seen)
            }
        }
    }

    func conformancePairs() -> [(concrete: TrussType.NominalType, protocol: Symbol.ProtocolSymbol)] {
        var result: [(concrete: TrussType.NominalType, protocol: Symbol.ProtocolSymbol)] = []
        var seen: Set<String> = []
        let nominalTypes = context.typeTable.values.compactMap { $0 as? TrussType.NominalType }
            .sorted { $0.name < $1.name }
        for nominalType in nominalTypes {
            guard let symbol = nominalType.symbol,
                  !(symbol is Symbol.ProtocolSymbol)
            else {
                continue
            }
            let conformances = symbol.conformances.filter { protocolSymbol in
                guard let typeId = protocolSymbol.typeId else {
                    return false
                }
                return context.typeTable[typeId] is TrussType.ProtocolType
            }.sorted { $0.name < $1.name }
            for protocolSymbol in conformances {
                let key = "(nominalType.id.id):(protocolType.id.id)"
                if seen.insert(key).inserted {
                    result.append((concrete: nominalType, protocol: protocolSymbol))
                }
            }
        }
        return result
    }

    func fieldIndex(of symbol: Symbol.VariableSymbol) -> Int? {
        guard let memberOf = symbol.memberOf,
              let owner = context.id2Symbol[memberOf] as? Symbol.NominalTypeSymbol,
              let typeId = owner.typeId,
              let type = context.typeTable[typeId]
        else {
            fatalError("unreachable: a stored property must belong to a declared nominal type")
        }
        _ = lower(type)
        return fieldIndexBySymbol[ObjectIdentifier(symbol)]
    }

    func metadataId(for type: TrussType.NominalType) -> Id.TIRMetadataId? {
        let lowered = lower(type)
        if let existing = metadataByType[lowered.id] {
            return existing
        }
        guard let classType = lowered as? TIRType.ClassType else {
            return nil
        }
        let record = registry.addMetadata(name: classType.displayText, typeId: classType.id)
        metadataByType[lowered.id] = record.id
        if let superclass = superclassType(of: type), let superId = metadataId(for: superclass) {
            record.superclass = superId
        }
        return record.id
    }

    private func registerClassMetadata(
        _ type: TrussType.NominalType, classType: TIRType.ClassType
    ) {
        if metadataByType[classType.id] != nil {
            return
        }
        let record = registry.addMetadata(name: classType.displayText, typeId: classType.id)
        metadataByType[classType.id] = record.id
        if let superclass = superclassType(of: type),
           let superLowered = lower(superclass) as? TIRType.ClassType,
           let superId = metadataByType[superLowered.id]
        {
            record.superclass = superId
        }
    }

    func lower(_ type: TrussType.TrussType) -> TIRType.TIRType {
        let lowered = lowerUnregistered(type)
        return lowered
    }

    func lowerUnregistered(_ type: TrussType.TrussType) -> TIRType.TIRType {
        switch type {
        case is TrussType.VoidType, is TrussType.NeverType, is TrussType.ErrorType:
            return registry.voidType()
        case let builtin as TrussType.BuiltinType:
            if let info = Builtin.typeInfos.first(where: { $0.name == builtin.name }) {
                return registry.primitiveType(kind: info.kind, bitWidth: info.bitWidth)
            }
            return registry.voidType()
        case let protocolType as TrussType.ProtocolType:
            return existentialType(protocolIds: [protocolId(for: protocolType)])
        case let nominal as TrussType.NominalType:
            return nominalType(nominal)
        case let optional as TrussType.GenericInstantiation
            where (optional.base as? TrussType.NominalType)?.name == "Optional":
            if let wrapped = optional.arguments.first {
                return optionalEnumType(wrapped)
            }
            return registry.voidType()
        case let pointer as TrussType.PointerType:
            return registry.pointerType(pointee: lower(pointer.pointee).id)
        case let tuple as TrussType.TupleType:
            return registry.tupleType(elements: tuple.elements.map {
                TIRType.TupleType.Element(label: $0.label, type: lower($0.type).id)
            })
        case let function as TrussType.FunctionType:
            return registry.functionType(
                parameters: function.parameters.map { lower($0.type).id },
                returnType: lower(function.returnType).id,
                isVariadic: function.isVariadic
            )
        case let closure as TrussType.ClosureType:
            return registry.closureType(
                parameters: closure.parameters.map { lower($0.type).id },
                returnType: lower(closure.returnType).id,
                isVariadic: closure.isVariadic
            )
        case let composition as TrussType.CompositionType:
            var protocolIds: [Id.TIRProtocolId] = []
            var seen = Set<Id.ASTTypeId>()
            collectProtocolIds(of: composition, into: &protocolIds, seen: &seen)
            return existentialType(protocolIds: protocolIds)
        case let instantiation as TrussType.GenericInstantiation:
            return lower(instantiation.base)
        case let variable as TrussType.TypeVariableType:
            if let binding = variable.binding {
                return lower(binding)
            }
            return registry.voidType()
        case let forall as TrussType.ForallType:
            return lower(forall.body)
        case _ as TrussType.GenericParamType:
            return registry.voidType()
        default:
            return registry.voidType()
        }
    }

    private func optionalEnumType(_ wrapped: TrussType.TrussType) -> TIRType.EnumType {
        let wrappedId = lower(wrapped).id
        if let existing = optionalEnums[wrappedId] {
            return existing
        }
        let name = "Optional<" + mangler.typeName(wrapped, modulePath: modulePath) + ">"
        let enumType = registry.enumType(
            name: name, displayName: "Optional<" + sourceTypeName(wrapped) + ">"
        )
        optionalEnums[wrappedId] = enumType
        enumType.cases = [("None", []), ("Some", [wrappedId])]
        return enumType
    }

    private func sourceTypeName(_ type: TrussType.TrussType) -> String {
        if let nominal = type as? TrussType.NominalType {
            return sourceNominalName(nominal)
        }
        if let builtin = type as? TrussType.BuiltinType {
            return builtin.name
        }
        return mangler.typeName(type, modulePath: modulePath)
    }

    private func sourceNominalName(_ type: TrussType.NominalType) -> String {
        var chain = [type.name]
        var current = type.symbol?.memberOf
        while let member = current, let owner = context.id2Symbol[member] {
            chain.append(owner.name)
            current = owner.memberOf
        }
        return chain.reversed().joined(separator: ".")
    }

    private func nominalType(_ type: TrussType.NominalType) -> TIRType.NominalType {
        if let existing = nominalInProgress[type.id] {
            return existing
        }
        let mangledName = mangler.nominalPath(type, modulePath: modulePath)
        let displayName = sourceNominalName(type)
        let lowered: TIRType.NominalType = switch type {
        case is TrussType.StructType:
            registry.structType(name: mangledName, displayName: displayName)
        case is TrussType.ClassType:
            registry.classType(name: mangledName, displayName: displayName)
        case is TrussType.EnumType:
            registry.enumType(name: mangledName, displayName: displayName)
        default:
            registry.structType(name: mangledName, displayName: displayName)
        }
        nominalInProgress[type.id] = lowered
        fillMembers(lowered, type: type)
        if let classType = lowered as? TIRType.ClassType {
            registerClassMetadata(type, classType: classType)
        }
        return lowered
    }

    private func fillMembers(_ lowered: TIRType.NominalType, type: TrussType.NominalType) {
        if let structType = lowered as? TIRType.StructType {
            var fields: [(name: String, type: Id.TIRTypeId)] = []
            for property in storedProperties[type.id] ?? [] {
                fieldIndexBySymbol[ObjectIdentifier(property.symbol)] = fields.count
                fields.append((name: property.name, type: lower(property.type).id))
            }
            structType.fields = fields
        } else if let classType = lowered as? TIRType.ClassType {
            var fields: [(name: String, type: Id.TIRTypeId)] = []
            if let superclassType = superclassType(of: type),
               let superLowered = nominalType(superclassType) as? TIRType.ClassType
            {
                fields = superLowered.fields
            }
            for property in storedProperties[type.id] ?? [] {
                fieldIndexBySymbol[ObjectIdentifier(property.symbol)] = fields.count
                fields.append((name: property.name, type: lower(property.type).id))
            }
            classType.fields = fields
        } else if let enumType = lowered as? TIRType.EnumType {
            enumType.cases = (enumCases[type.id] ?? []).map {
                (name: $0.name, associatedTypes: $0.types.map { lower($0).id })
            }
        }
    }

    private func superclassType(of type: TrussType.NominalType) -> TrussType.ClassType? {
        guard let symbol = type.symbol as? Symbol.ClassSymbol,
              let superclassSymbol = symbol.superclass,
              let typeId = superclassSymbol.typeId
        else {
            return nil
        }
        return context.typeTable[typeId] as? TrussType.ClassType
    }
}
