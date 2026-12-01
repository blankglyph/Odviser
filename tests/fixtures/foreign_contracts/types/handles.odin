package handles

Statement :: struct {}
Handle :: ^Statement
Output :: ^Handle
Bytes :: uint
ALLOCATE :: "SDL_" + "malloc"
