#+build !windows
package engine

import "core:os"
import "core:time"

read_catalog_directory :: proc(path:string,children:^[dynamic]string,job:^Job) -> (pkg:Catalog_Package_Files) {
    pkg.path=path
    dir,err:=os.open(path); if err!=nil { return }; defer os.close(dir)
    it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
    for info in os.read_directory_iterator(&it) {
        if job!=nil && is_stopping(job) { return }
        if info.type==.Regular || info.type==.Directory {
            catalog_directory_entry(&pkg,children,info.name,info.type==.Directory,info.size,time.time_to_unix_nano(info.modification_time))
        }
    }
    return
}
