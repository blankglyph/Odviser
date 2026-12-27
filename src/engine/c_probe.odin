package engine

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:time"

// All commands and switches come from Odviser. Do not use the project's
// compiler setting, compilation commands, source text or a shell here.
C_Probes :: struct {
    inputs:^C_Inputs,
    paths,env:[dynamic]string,
    start:time.Tick,
}

c_installed_path :: proc(inputs:^C_Inputs,path:string) -> bool {
    context.allocator=context.temp_allocator
    if !os.is_absolute_path(path) || path_is_within(inputs.catalog.root,path) { return false }
    when ODIN_OS==.Windows {
        return validate_plain_path(path)==""
    } else {
        real,err:=os.get_absolute_path(path,context.allocator)
        return err==nil && !path_is_within(inputs.catalog.root,real)
    }
}

c_probes :: proc(inputs:^C_Inputs) -> (p:C_Probes) {
    p.inputs=inputs
    p.start=time.tick_now()
    paths,_:=os.split_path_list(os.get_env("PATH",context.temp_allocator),context.temp_allocator)
    for path in paths {
        if c_installed_path(inputs,path) { append(&p.paths,absolute_path(path)) }
    }
    // GUI launches can have a minimal PATH. Use installed tool locations
    // only after the user's absolute PATH entries.
    when ODIN_OS==.Windows {
        if base:=os.get_env("ProgramFiles",context.temp_allocator); base!="" {
            append(&p.paths,join_path(base,"LLVM","bin"))
        }
    } else {
        when ODIN_OS==.Darwin { append(&p.paths,"/opt/homebrew/bin") }
        append(&p.paths,"/usr/local/bin","/usr/bin","/bin")
    }
    separator:=";" if ODIN_OS==.Windows else ":"
    append(&p.env,cat("PATH=",strings.join(p.paths[:],separator)),"LC_ALL=C","HOMEBREW_NO_AUTO_UPDATE=1","HOMEBREW_NO_ANALYTICS=1")
    for key in ([]string{"HOME","USER","SystemRoot","ProgramFiles","ProgramFiles(x86)","USERPROFILE","TEMP","TMP",
                           "DEVELOPER_DIR","SDKROOT","MSYSTEM","PKG_CONFIG_PATH","PKG_CONFIG_LIBDIR","PKG_CONFIG_SYSROOT_DIR"}) {
        if value:=os.get_env(key,context.temp_allocator); value!="" { append(&p.env,cat(key,"=",value)) }
    }
    return
}

c_tool :: proc(p:^C_Probes,name:string) -> string {
    file:=name
    when ODIN_OS==.Windows { file=cat(name,".exe") }
    for dir in p.paths {
        path:=join_path(dir,file)
        if os.is_file(path) && c_installed_path(p.inputs,path) { return path }
    }
    return ""
}

// A single pipe is enough. The compiler prints search paths on stderr,
// package tools on stdout. Read while waiting so a full pipe cannot stall
// an index. The time and output budgets apply even to broken installations.
c_probe :: proc(p:^C_Probes,exe:string,args:[]string,stderr:=false,max_bytes:=128*1024,stop:^bool=nil,success:^bool=nil) -> string {
    if success!=nil { success^=false }
    if exe=="" || !c_installed_path(p.inputs,exe) || !os.is_file(exe) { return "" }
    job:=p.inputs.job
    if job!=nil && is_stopping(job) || stop!=nil && sync.atomic_load(stop) || time.tick_since(p.start)>=4*time.Second { return "" }
    command:[dynamic]string
    append(&command,exe); append(&command,..args)
    start:=time.tick_now()
    sync.mutex_lock(&process_creation_mutex)
    reader,writer,pipe_err:=os.pipe()
    if pipe_err!=nil { sync.mutex_unlock(&process_creation_mutex); return "" }
    defer os.close(reader)
    desc:=os.Process_Desc{command=command[:],env=p.env[:],working_dir=filepath.dir(exe)}
    if stderr { desc.stderr=writer } else { desc.stdout=writer }
    process,err:=os.process_start(desc)
    os.close(writer)
    sync.mutex_unlock(&process_creation_mutex)
    if err!=nil { return "" }
    done:=false
    defer if !done {
        _=os.process_kill(process)
        _,_=os.process_wait(process)
    }
    buf:[4096]u8
    data:[dynamic]u8
    for {
        if job!=nil && is_stopping(job) || stop!=nil && sync.atomic_load(stop) || time.tick_since(start)>1500*time.Millisecond ||
           time.tick_since(p.start)>4*time.Second { return "" }
        if available,_:=os.pipe_has_data(reader); available {
            n,_:=os.read(reader,buf[:])
            if n>0 {
                if len(data)+n>max_bytes { return "" }
                append(&data,..buf[:n])
                continue
            }
        }
        if done {
            if success!=nil { success^=true }
            return string(data[:])
        }
        state,wait_err:=os.process_wait(process,timeout=0)
        if wait_err!=nil && wait_err!=.Timeout { return "" }
        if state.exited {
            done=true
            if state.exit_code!=0 { return "" }
        } else { time.sleep(2*time.Millisecond) }
    }
}
