# Hands-on tutorials

Start in **Relationships → Call paths**. Choose **Callers of** to find the procedures that call your selection, or **Calls from** to see the procedures it calls. Each arrow points from caller to callee. Click one to inspect that occurrence in **Source**.

| Try it in the editor | What you’ll find |
| --- | --- |
| [Find who calls dispatch](../../demos/control-flow/README.md#find-who-calls-dispatch) | Three callers in two files, each linked to its call site. |
| [Follow a definition across files](follow-a-definition.md) | A jump from a call in `loops.odin` to its definition and back. |
| [Trace a call path across packages](exploring-source.md#follow-a-call-from-main) | One route from `main` to `left.finish` through two intermediate procedures. |
| [Explore relationships between declarations](relationship-views.md) | Everything `ship` uses and everything that uses it, sorted by calls, types, data, and imports. |
| [Follow ownership across a channel](channel-handoff.md) | The cleanup call on a failed send and the helper that releases the payload. |

![Incoming call graph for dispatch with callers grouped under branches.odin and loops.odin and the selected call shown below.](../screenshots/dispatch-callers.png)

[All documentation](../README.md)
