Read [AGENTS.md](AGENTS.md) first: the work model, the commands, and the rules of commits and lands.

# Conventions of charttable

## The C API

`include/charttable.h` is the public C API, and `src/capi.zig` implements it. Hold each new or changed function against these rules:

- There is one opaque handle, and one lock in it. Each function that takes the handle takes it first, and does nothing or gives `CHARTTABLE_ERR_HANDLE` when it is NULL.
- A name starts with `charttable_`.
- A call that can fail gives `CHARTTABLE_OK` (0) or a negative `CHARTTABLE_ERR_*`. The header names each function that gives another value.
- A returned pointer is borrowed until the next call of the same function. No call gives memory that the host must free.
- Input bytes are copied before the call returns.
- Positions and sizes of the view are in points. The sizes of a surface and of an image are in pixels.
- The library reads no clock and uses no network. The host gives the time and the bytes.
- A callback of the host runs with the lock released, so it can call the API.

A function of the header has an entry in `docs/reference/` in the same commit ([docs/reference/README.md](docs/reference/README.md)). `scripts/docs-check.sh` checks it.

## The design

- Nothing in the code depends on one kind of map. The style gives the look.
- The library implements the published style spec. Give a diagnostic for each part of a style that the library does not draw.
- [DESIGN.md](DESIGN.md) has the design. When it differs from the code, the code is correct.

## The docs

[docs/README.md](docs/README.md) says how to build the docs site.
