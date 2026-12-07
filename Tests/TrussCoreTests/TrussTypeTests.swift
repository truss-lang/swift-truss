import Testing
import TrussCore

@Test
func builtinTypesAreInternedByName() {
    let context = Context()
    #expect(context.builtinType("Int32") === context.builtinType("Int32"))
    #expect(context.builtinType("Int32") !== context.builtinType("Int64"))
    #expect(context.builtinType("Int32").text == "Int32")
}

@Test
func nominalTypesAreInternedByIdentity() {
    let context = Context()
    let first = context.structType(id: Id.ASTTypeId(0), name: "S")
    #expect(first === context.structType(id: Id.ASTTypeId(0), name: "S"))
    #expect(first !== context.structType(id: Id.ASTTypeId(1), name: "S"))
    #expect(first !== context.structType(id: Id.ASTTypeId(0), name: "T"))
    #expect(first !== context.classType(id: Id.ASTTypeId(0), name: "S"))
    #expect(first.text == "S")
}

@Test
func pointerTypesAreInternedByPointeeAndNullability() {
    let context = Context()
    let pointee = context.builtinType("Int32")
    #expect(context.pointerType(pointee) === context.pointerType(pointee))
    #expect(context.pointerType(pointee) !== context.pointerType(pointee, isNonnull: true))
    #expect(context.pointerType(pointee, isNonnull: true).text == "Int32*!")
}

@Test
func tupleTypesAreInternedByLabelsAndElements() {
    let context = Context()
    let int32 = context.builtinType("Int32")
    let bool = context.builtinType("Bool")
    let tuple = context.tupleType([
        TrussType.TupleType.Element(label: "a", type: int32),
        TrussType.TupleType.Element(label: nil, type: bool),
    ])
    #expect(tuple === context.tupleType([
        TrussType.TupleType.Element(label: "a", type: int32),
        TrussType.TupleType.Element(label: nil, type: bool),
    ]))
    #expect(tuple !== context.tupleType([
        TrussType.TupleType.Element(label: "b", type: int32),
        TrussType.TupleType.Element(label: nil, type: bool),
    ]))
    #expect(tuple.text == "(a: Int32, Bool)")
}

@Test
func functionTypesAreInternedByShape() {
    let context = Context()
    let int32 = context.builtinType("Int32")
    let parameter = TrussType.FunctionType.Parameter(label: "a", type: int32)
    let function = context.functionType(parameters: [parameter], returnType: int32)
    #expect(function === context.functionType(parameters: [parameter], returnType: int32))
    #expect(function !== context.functionType(parameters: [parameter], isThrowing: true, returnType: int32))
    #expect(function !== context.functionType(
        parameters: [TrussType.FunctionType.Parameter(label: "b", type: int32)], returnType: int32
    ))
    #expect(function.text == "func(a: Int32) -> Int32")
    #expect(
        context.closureType(parameters: [TrussType.ClosureType.Parameter(label: nil, type: int32)], returnType: int32)
            .text == "(Int32) -> Int32"
    )
}

@Test
func piTypesAreInternedWithoutBinderName() {
    let context = Context()
    let prop = context.sortType(.Zero)
    let first = context.piType(binderName: "x", domain: prop, codomain: context.boundVariableType(0))
    #expect(first === context.piType(binderName: "y", domain: prop, codomain: context.boundVariableType(0)))
    #expect(first !== context.piType(binderName: "x", domain: prop, codomain: context.boundVariableType(1)))
    #expect(first.text == "(x: Sort(0)) -> _0")
}

@Test
func sigmaTypesAreInternedWithoutBinderName() {
    let context = Context()
    let int32 = context.builtinType("Int32")
    let first = context.sigmaType(binderName: "x", domain: int32, codomain: context.boundVariableType(0))
    #expect(first === context.sigmaType(binderName: "y", domain: int32, codomain: context.boundVariableType(0)))
    #expect(first !== context.sigmaType(binderName: "x", domain: int32, codomain: context.boundVariableType(1)))
    #expect(first.text == "(x: Int32) * _0")
}

@Test
func applicationTypesAreInternedByBaseAndArguments() {
    let context = Context()
    let box = context.structType(id: Id.ASTTypeId(0), name: "Box")
    let int32 = context.builtinType("Int32")
    let applied = context.applicationType(base: box, arguments: [int32])
    #expect(applied === context.applicationType(base: box, arguments: [int32]))
    #expect(applied !== context.applicationType(base: box, arguments: [context.builtinType("Int64")]))
    #expect(applied.base === box)
    #expect(applied.text == "Box<Int32>")
}

@Test
func literalAndConstantTypesAreInternedByValue() {
    let context = Context()
    #expect(context.literalType(.Int(3)) === context.literalType(.Int(3)))
    #expect(context.literalType(.Int(3)) !== context.literalType(.Int(4)))
    #expect(context.literalType(.Int(3)).text == "3")
    #expect(context.constantType(Id.SymbolId(7)) === context.constantType(Id.SymbolId(7)))
    #expect(context.constantType(Id.SymbolId(7)) !== context.constantType(nil))
    #expect(context.constantType(Id.SymbolId(7)).text == "#7")
}

@Test
func sortTypesAreInternedByLevel() {
    let context = Context()
    #expect(context.sortType(.Zero) === context.sortType(.Zero))
    #expect(context.sortType(.Zero) !== context.sortType(.Succ(.Zero)))
    #expect(context.sortType(.Zero).text == "Sort(0)")
    #expect(context.sortType(.Succ(.Zero)).text == "Sort(succ(0))")
    #expect(context.sortType(.Max(.Zero, .Succ(.Zero))).text == "Sort(max(0, succ(0)))")
}

@Test
func shiftReconstructsInternedTypes() {
    let context = Context()
    let pi = context.piType(
        binderName: "x",
        domain: context.boundVariableType(0),
        codomain: context.boundVariableType(1),
    )
    #expect(pi.shifted(by: 0, context: context) === pi)
    let shifted = pi.shifted(by: 2, context: context) as? TrussType.PiType
    #expect(shifted?.domain === context.boundVariableType(2))
    #expect(shifted?.codomain === context.boundVariableType(3))
    #expect(pi.shifted(by: 2, context: context) === shifted)
}

@Test
func lambdaShiftKeepsBoundVariables() {
    let context = Context()
    let bound = context.lambdaType(binderName: "x", body: context.boundVariableType(0))
    #expect(bound.shifted(by: 1, context: context) === bound)
    let loose = context.lambdaType(binderName: "x", body: context.boundVariableType(1))
    #expect(
        loose.shifted(by: 1, context: context)
            === context.lambdaType(binderName: "x", body: context.boundVariableType(2))
    )
}

@Test
func substitutionRemovesTheMatchedBinder() {
    let context = Context()
    let int32 = context.builtinType("Int32")
    let pi = context.piType(
        binderName: "x",
        domain: context.boundVariableType(0),
        codomain: context.boundVariableType(1),
    )
    let substituted = pi.substituted(index: 0, with: int32, context: context)
    #expect(substituted === context.piType(binderName: "x", domain: int32, codomain: int32))
    #expect(pi.substituted(index: 0, with: int32, context: context) === substituted)
    #expect(
        context.boundVariableType(2).substituted(index: 0, with: int32, context: context)
            === context.boundVariableType(1)
    )
}

@Test
func typeVariablesAndGenericParamsRenderByName() {
    let context = Context()
    #expect(context.typeVariableType(Id.TypeVariableId(3), "T").text == "T")
    #expect(context.typeVariableType(Id.TypeVariableId(3)).text == "T3")
    #expect(context.genericParamType("U").text == "U")
}
