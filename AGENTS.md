# Using lde

This project is built using lde. Read https://lde.sh/llms.txt for everything you need
to know about building, running, handling dependencies and running tests.

# Performance

This library runs inside apps that redraw every frame (beat, on phones too). Code on a per-frame
path -- layout, the UI walk, text measuring and shaping, quad batching, command recording, submit
-- must not allocate and must stay JIT-compilable:

- No functions created in hot code (`FNEW`), no closures over loop locals (`UCLO`), no varargs
  forwarding (`VARG`). Hoist to module level and pass state as arguments.
- No per-frame tables, strings or `ffi.new`/`ffi.typeof`; reuse scratch tables and buffers.
- No recursion in per-frame tree passes (use an explicit stack), no loop nested in a hot loop
  (flatten or call out), few live values across branches (rare cases go to their own function or
  a second pass), no long argument lists on hot calls (fill one reused ffi struct instead).
- Read ffi struct fields through references kept in Lua tables rather than indexing cdata arrays
  per element.
- A C function that calls back into Lua must be called from a `jit.off` function, or LuaJIT
  panics with `bad callback`.
- Pass pointers between threads as their raw bytes in a string, never as a Lua number.

Measure before and after: `lde run --jit` at two frame counts (a site whose abort count grows
with frames aborts every frame), and `--memprof` for allocation sites. beat's
`docs/performance.md` has the full list and the tools that measure it.

`lde run` in `packages/hood-bench` draws the same frames with hood and by hand, with nothing but the functions of
the driver, and prints the time and the garbage of both. Run it before and after a change to an encoder or a queue.
