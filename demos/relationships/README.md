# Relationships demo

A two-package parcel depot for the [relationships tutorial](../../docs/tutorials/relationship-views.md). `depot` in [main.odin](main.odin) accepts parcels and ships them. `route` in [route/route.odin](route/route.odin) picks and loads vans. Between them, the code has calls, type uses, global and constant references, a package import, a call inside `when ODIN_DEBUG`, and a call through a procedure parameter.

```powershell
./build/Odviser.exe --explore demos/relationships --workspace build/relationships-tutorial
```

To run the program, use `odin run demos/relationships -out:build/relationships-demo.exe`. It loads two parcels, rejects the 45 kg one, and prints `Parcels sent: 2`.
