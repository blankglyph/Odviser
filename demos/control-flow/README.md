# Control-flow demos

Which parts of the parcel-routing demo can dispatch a van? Odviser finds three callers across two files. Select a call arrow to read the exact Odin statement behind it.

![Callers of dispatch grouped by source file. The arrow from if_else is selected and branches.odin line 15 is visible below.](../../docs/screenshots/dispatch-callers.png)

## Find who calls dispatch

1. [Build Odviser](../../README.md#build-and-launch), then open the examples from the repository root. On Linux, use `./build/Odviser` in place of `./build/Odviser.exe`.

   ```powershell
   ./build/Odviser.exe --explore demos/control-flow --workspace build/control-flow-workspace
   ```

2. Choose **Relationships** above the workspace. In **Source Explorer**, expand `branches.odin` and double-click the `dispatch` procedure.
3. Click **Call paths**, then **Callers of**. Enable **Group by file** to match the screenshot. Two callers, `if_else` and `early_return`, are in [branches.odin](branches.odin). The third, `dispatch_after_checks`, is in [loops.odin](loops.odin).
4. Click the arrow **from `if_else` to `dispatch`**. The Source panel shows `dispatch()` at `branches.odin:15`. In the Inspector, click **Open in Source tab** to read the surrounding lines. The call comes after the `if/else`, so either choice of van reaches it.
5. Close that source tab to return to the map. Pick the arrow from `early_return` and open its call site. This time a guard returns before `dispatch()` when `ready` is false. Both procedures are callers, but they reach the call under different conditions.

To follow the third caller from its file, try [Follow a definition across files](../../docs/tutorials/follow-a-definition.md).

## Control-flow example reference

Open the parcel-routing examples in Odviser's Visual Code view. In the Source Explorer, expand `branches.odin` and open `if_else`. Follow the white wires between square sockets. **True** leads to `load_express`, **Else** leads to `load_standard`, and both calls lead to the same `dispatch` input.

| Procedure | What to follow |
| --- | --- |
| `if_else` in [branches.odin](branches.odin) | Two loading paths split and rejoin at dispatch. |
| `else_if` in [branches.odin](branches.odin) | **True**, **Else If 1**, and **Else** store different parcel sizes. All three wires reach one **Return**. |
| `early_return` in [branches.odin](branches.odin) | When the van is unready, the wire ends at **Return**. The other wire goes straight to `dispatch`. |
| `switch_zone` in [switches.odin](switches.odin) | Follow **Case 1, 2**, **Case 3**, and **Default** from **Switch** to the stores for local, regional, and manual routing. All three paths meet at **Return**. |
| `type_switch_label` in [switches.odin](switches.odin) | Follow **Case int** to the tracking-number call, **Case string** to the recipient call, and **Default** to label review. |
| `dispatch_after_checks` in [loops.odin](loops.odin) | Follow **Body** to **If / Else**. **Continue** returns to **Repeat** on the range. **Break** and the range's **Exit** both reach `dispatch`. |
| `sum_weights` in [loops.odin](loops.odin) | A negative weight leads to **Break** and then **Return**. Zero goes through **Continue** to the range. A positive weight updates `total` before taking the return wire to the next iteration. |

On either switch, **Enter** opens the ordered case tests. Select a case in the Inspector to focus its body. **Tab** returns to the previous view. **Fit all** brings the entire current graph into view.

To run every route and compare the printed results with the graphs, run the demo from the repository root.

```powershell
odin run demos/control-flow -out:build/control-flow-demo.exe
```

The final example reads `3, 0, 4, -1, 9` and prints `Total weight 7`. It skips zero, adds 3 and 4, and stops before reaching 9.
