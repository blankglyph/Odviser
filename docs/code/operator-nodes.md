# Standardized operator nodes

Odviser uses a single persisted Operator node with typed families: Integer Math, Float Math, Boolean Logic, and String Operators. The family controls the card title/color and available operations. A/B type selectors and a searchable Operation dropdown are available on each authored card and in its inspector. Unary, binary, and ternary operations share stable A/B/C inputs; comparisons return bool. Hidden inputs retain their values and links when an operation no longer needs them.

Supported concrete scalar types are `int`, `uint`, `i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64`, `f32`, `f64`, `bool`, and `string`. Binary operations normally require identical types. Integer shifts use an unsigned count and can therefore use a different B type. Unary choices depend on A. String operations include equality, ordered comparisons, and Length. Length emits `len` and returns the byte count as an `int`. Complex numbers, vectors, matrices, and named type aliases are outside this first registry.

Every authored unconnected value socket can hold a persisted default. Numeric fields use typed literals, bool fields accept true/false, and string fields contain raw text that the generator quotes and escapes. Other concrete sockets accept restricted literal/composite syntax, including slices, structs, enum members, and nil; the Odin compiler checks the actual type. Calls and statements must use nodes. Connecting a wire overrides the default without deleting it; removing the wire restores it. Invalid drafts remain visible, saved, and undoable, and block generation instead of silently using an older value.

Generated operations retain Odin semantics, including integer division/remainder and explicit type conversion. Compile-time domain errors and constant overflow are reported by Odin. Math nodes emit normal expressions or calls to `core:math`; the editor does not run a separate math evaluator. The project loader accepts version 2. Arithmetic nodes such as Multiply still occur in current-format projects, including the bundled demo. Source-body projections use the same cards for resolved scalar operators and compiler builtins while remaining read-only.

## Reading operators in Visual Code

For `ready && validate(item)`, follow `ready` to **Evaluate if true**. Select that card and press **Enter**, or choose **Open right operand** in the inspector, to see the call to `validate` and its result. For `||`, **Evaluate if false** owns the right operand. Nested conditions have their own scopes.

Comparisons, membership tests, ranges, and arithmetic keep their operator and both operand wires when Odviser can identify the syntax. A socket shows `?` when its type is unresolved. Implicit members such as `.Ready` have their own value cards and take their type from the surrounding expression when available.

## Blender research

Blender's [Integer Math implementation](https://raw.githubusercontent.com/blender/blender/main/source/blender/nodes/function/nodes/node_fn_integer_math.cc) declares typed sockets, stores the selected operation as a node property, displays an enum selector, and toggles second/third socket availability according to the operation. It dispatches evaluation using that property and supplies operation-specific initial defaults. Its [float Math implementation](https://raw.githubusercontent.com/blender/blender/main/source/blender/nodes/shader/nodes/node_shader_math.cc) similarly combines an operation selector with typed sockets, operation-specific labels, and arity changes. Blender's [node-parts documentation](https://docs.blender.org/manual/en/3.1/interface/controls/nodes/parts.html) describes editable unconnected input defaults and linked socket values.

Odviser independently implements these interaction patterns using its Odin graph model, its own SDL3-backed controls, and the code generator. Its type filter follows the [Odin language documentation](https://odin-lang.org/docs/overview/) and compiler checks rather than Blender's numerical coercions or evaluation rules. This keeps the graph's types and behavior aligned with the program it generates.

## Verification

The engine suite tests advertised operations with the Odin compiler, linked/default precedence and executable results, numeric limits, invalid drafts, composite defaults, type/arity changes, parked wires, JSON/history, arithmetic node compatibility, and read-only source projection. The [native operator smoke test](../../src/app/operator_smoke.odin) also checks editing, wiring and compiled results in authoring builds. The current release disables that fixture. Use the [exploration smoke test](../../README.md#exploration-smoke-test) for desktop navigation.
