# Follow a definition across files

The parcel depot calls `dispatch()` after checking its vans. Find that call in `loops.odin`, visit its definition in `branches.odin`, and use source history to return to the loop.

## Find the call

[Build Odviser](../../README.md#build-and-launch) and run the following from the repository root. If you already have the [caller tutorial](../../demos/control-flow/README.md#find-who-calls-dispatch) open, use the same window. On Linux, use `./build/Odviser` with the same arguments.

```powershell
./build/Odviser.exe --explore demos/control-flow --workspace build/control-flow-workspace
```

1. Double-click the filename **loops.odin** in **Source Explorer** to open the whole file. Choose **Source** above the workspace and **Outline** on the right.
2. In the outline, click **dispatch_after_checks**. Odviser highlights the declaration on line 3. Read down to line 11, where `dispatch()` runs after the loop.
3. With **Definition links** checked, hover over the name `dispatch` on line 11. The tooltip gives the procedure signature and its destination, `branches.odin:7`.

![Hovering over dispatch on line 11 shows its signature and the file and line of its definition.](../screenshots/definition-link.png)

## Visit the definition and come back

1. Click the linked name. Odviser opens [branches.odin](../../demos/control-flow/branches.odin) and highlights the definition. Its body calls `fmt.println("Dispatch the van")`.
2. Click **Back** above the source. You’re back in [loops.odin](../../demos/control-flow/loops.odin), with the caller in view. **Forward** revisits the definition.

![The highlighted dispatch definition on line 7 of branches.odin calls fmt.println, with dispatch selected in the file outline.](../screenshots/dispatch-definition.png)
