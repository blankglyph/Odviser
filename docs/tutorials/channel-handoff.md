# Follow ownership across a channel

If a channel rejects a parcel, who releases the string inside it? Use Odviser’s **Handoffs** view to follow the failed send from the sender to the exact cleanup statement in the [parcel depot source](../../tests/fixtures/memory_handoff/post.odin).

## Open the depot

[Build Odviser](../../README.md#build-and-launch), then run this from the repository root. The depot opens read-only, with the exploration workspace under `build`. On Linux, use `./build/Odviser` with the same arguments.

```powershell
./build/Odviser.exe --explore tests/fixtures/memory_handoff --workspace build/tutorial-handoffs
```

1. Click **Memory overview** at the top right. Once the analysis is ready, select **Handoffs** and click **Choose channel**. Pick **Dock.ready**, which carries values of type `Parcel`.
2. Read the top row from **Sender** through **Queue** to **Consumer**. That is the successful route. Now follow the downward arrow from **Sender** to **Send failed**. Select that card, then the **Payload cleanup** row containing `retire(&leftover)` below the diagram.

![Dock.ready handoff diagram with Send failed selected. Source evidence shows retire(&leftover) in deliver and delete(box.content) in retire.](../screenshots/channel-handoff.png)

## Verify who does the cleanup

1. Under **Transition source** on the right, choose **Open source**. In `deliver`, find `accepted := wire.try_send(port.ready, outgoing)`. Inside `if !accepted`, the sender copies `outgoing` into `leftover` and calls `retire(&leftover)`.
2. Return to the **Memory overview** tab. Under **Supporting statement**, choose **Open source**. The helper `retire` calls `delete(box.content)` and then clears the parcel with `box^ = {}`. The first link shows when cleanup runs. The second shows what it releases.
3. Compare another path. Return to **Handoffs**, select **Shutdown**, and find `retire(&remainder)` in `stop`. On this path, a parcel made it into the queue. The shutdown loop drains it and releases its contents before destroying the channel.

These routes come from the indexed source. Each card counts source transitions, so the count stays the same regardless of how many parcels a running program sends. [More about the Memory overview](../procedure-graphs.md#see-where-a-projects-memory-lives)
