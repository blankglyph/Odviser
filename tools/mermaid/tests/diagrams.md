# Mermaid preview cases

## Boot sequence with a note

~~~mermaid
sequenceDiagram
    participant FW as Firmware
    participant L as Loader
    participant K as Kernel
    participant I as Init
    participant S as Services
    FW->>L: Load executable
    L->>L: Check images
    L->>FW: Finish boot
    L->>K: Jump to the entry point
    Note over FW: Firmware services have stopped
    K->>K: Configure memory
    K->>I: Start init
    I->>S: Launch services
~~~

## state

~~~mermaid
stateDiagram-v2
    [*] --> Ready
    Ready --> Running : dispatch
    Running --> Ready : yield
    Running --> Waiting : read
    Waiting --> Ready : wake
    Running --> [*]
~~~

## class

~~~mermaid
classDiagram
    class Process {
        +int pid
        +start()
        +stop()
    }
    class Thread {
        +int tid
        +run()
    }
    Process "1" *-- "many" Thread : owns
~~~

## er

~~~mermaid
erDiagram
    PROCESS ||--o{ THREAD : owns
    PROCESS {
        int id PK
        string name
    }
    THREAD {
        int id PK
        int processId FK
    }
~~~

## cycle

~~~mermaid
flowchart TD
    subgraph Scheduler
    Ready([Ready]) --> Run{Runnable?}
    Run -->|yes| Dispatch[Run task]
    Dispatch -.-> Ready
    end
    Run -->|no| Idle[Idle]
~~~

## gantt

~~~mermaid
gantt
    title Boot milestones
    dateFormat YYYY-MM-DD
    section Firmware
    Initialize :a1, 2026-01-01, 3d
    section Runtime
    Start services :after a1, 2d
~~~

## timeline

~~~mermaid
timeline
    title Startup
    Power : Firmware
    Boot : Loader : Kernel
    Runtime : Init : Services
~~~

## mindmap

~~~mermaid
mindmap
    root((Kernel))
        Scheduler
            Threads
            Queues
        Drivers
            Timers
            Disks
~~~

## pie

~~~mermaid
pie title Distribution
    "Boot" : 12
    "Init" : 27
    "Runtime" : 61
~~~

## xy

~~~mermaid
xychart-beta
    title "Throughput"
    x-axis [Jan, Feb, Mar]
    y-axis "Requests" 0 --> 100
    bar [20,40,55]
    line [25,30,70]
~~~

## sequence

~~~mermaid
sequenceDiagram
    autonumber
    User->>+Kernel: request
    Kernel-->>-User: response
~~~

## packet

~~~mermaid
packet-beta
    0-7: "Opcode"
    8-15: "Flags"
    16-31: "Length"
~~~

## block

~~~mermaid
block-beta
    columns 3
    core["Kernel"] loader["Loader"] init["Init"]
~~~

## architecture

~~~mermaid
architecture-beta
    group api(cloud)[Compute]
    service db(database)[Storage] in api
    service server(server)[Runtime] in api
    db:R -- L:server
~~~

## git

~~~mermaid
gitGraph
    commit
    branch feature
    checkout feature
    commit
    checkout main
    merge feature
~~~

## journey

~~~mermaid
journey
    title Build a project
    section Developer
      Edit files: 4: Alice
      Compile: 5: Alice
~~~

## quadrant

~~~mermaid
quadrantChart
    title Tasks
    x-axis Low --> High
    y-axis Short --> Long
    Test: [0.25, 0.5]
    Build: [0.65, 0.8]
~~~

## sankey

~~~mermaid
sankey-beta
Kernel,Drivers,31
Kernel,Runtime,20
~~~

## kanban

~~~mermaid
kanban
    backlog[Backlog]
        task1[Build]
    done[Complete]
        task2[Plan]
~~~

## c4

~~~mermaid
C4Context
    Person(user, "Developer")
    System(tool, "Editor")
    Rel(user, tool, "Runs")
~~~

## radar

~~~mermaid
radar-beta
    title Performance
    axis cpu["CPU"], ram["Memory"], io["Storage"]
    curve a["Device"]{ 80, 40, 60 }
~~~

## treemap

~~~mermaid
treemap-beta
    "System"
        "Kernel": 40
        "Runtime": 60
~~~

## requirement

~~~mermaid
requirementDiagram
    requirement boot {
        id: 1
        text: Boot the machine
        risk: high
        verifymethod: test
    }
    element loader {
        type: software
    }
    loader - satisfies -> boot
~~~

## zenuml

~~~mermaid
zenuml
    Client->Server.request()
~~~

## agentflow

~~~mermaid
agentflow-beta LR
    flow Load[Startup]
        Read[Read] --> Validate[Check]
    end
~~~

## cynefin

~~~mermaid
cynefin-beta
    title Failure modes
    clear
        "Missing files"
    complex
        "Timing issues"
~~~

## eventmodeling

~~~mermaid
eventmodeling
    tf 01 ui Desktop
    tf 02 cmd StartService
    tf 03 evt ServiceStarted
~~~

## ishikawa

~~~mermaid
ishikawa-beta
    Boot delay
        Firmware
            Device probe
        Kernel
            Driver start
~~~

## json

~~~mermaid
json-beta
{"name":"Kernel", "threads": 3}
~~~

## yaml

~~~mermaid
yaml-beta
name: Kernel
threads: 3
~~~

## railroad

~~~mermaid
railroad-beta
id = sequence(terminal("T"), terminal("0")) ;
~~~

## swimlane

~~~mermaid
swimlane-beta LR
    subgraph User
        R[Request]
    end
    subgraph Kernel
        A[Response]
    end
    R --> A
~~~

## tree

~~~mermaid
treeView-beta
    "boot"
        "kernel.elf"
        "boot.tar"
~~~

## usecase

~~~mermaid
usecase-beta
actor Developer
A[Compile code]
Developer --> A
~~~

## venn

~~~mermaid
venn-beta
  set A["User"]:20
  set B["Kernel"]:12
  union A,B["Shared"]:6
~~~

## wardley

~~~mermaid
wardley-beta
title Editor
anchor Developer [0.85, 0.40]
component Compiler [0.55, 0.60]
Developer -> Compiler
~~~

## Information

~~~mermaid
info
~~~
