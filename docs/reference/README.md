# The format of the reference

The reference has one entry for each function of the C API. The entries are in the files `docs/reference/*.tcl`. The plugin `docs/fm/reference.tcl` makes a page of each entry at `reference/NAME/`, a page of each group, and the index at `reference/`. The key `reference` of `site.fm` puts each entry in the search.

A file is a list of declarations, and can have more than one entry. A line that starts with `#` outside an entry is a comment. The plugin reads a file as data, and runs none of it. Braces in a text must be in pairs.

```tcl
command charttable_resize {
    group {c:Surface}
    synopsis {int charttable_resize(charttable *, uint32_t w_pt, uint32_t h_pt);}
    summary {Sets the size of the view in points.}
    description {
        Markdown text.
    }
    argument w_pt { summary {The width in points.} }
    returns {`CHARTTABLE_OK`, or a negative status.}
    status CHARTTABLE_ERR_ARG {A size is 0.}
    code c {
        charttable_resize(ct, 800, 600);
    }
    see {charttable_attach_surface charttable_set_pixel_density}
}
```

## The declarations

| Declaration | Count | Value |
|---|---|---|
| `group` | one | The group of the index: `c:TITLE`. The groups have the order of the files, and then of their first entry. |
| `synopsis` | one or more | The C prototype of the function, as in the header. |
| `summary` | one | One sentence: what the function does. |
| `description` | at most one | Markdown text. |
| `argument NAME BODY` | any | An argument. BODY has `summary`. |
| `returns TEXT` | at most one | The result of the function. |
| `status CODE TEXT` | any | An error status of the function, and when the function gives it. |
| `code LANG TEXT` | any | An example. |
| `zig BODY` | at most one | The Zig form of the function, in a tab of the page. BODY has `none TEXT` when the Zig module has no form, with the reason. Else BODY has one `synopsis` for each signature, and can have `description` and `code`. |
| `see LIST` | at most one | The names of other entries. |

Write the text of an entry from the code, with the rules of [WRITING.md](../../WRITING.md).

## The check

`scripts/docs-check.sh` compares the entries with `include/charttable.h`. It fails when a function of the header has no entry, when an entry has no function in the header, and when a function has two entries.

`tclsh tools/check-reference.tcl` compares the content too. It fails when:

- A synopsis is different from the prototype in the header, or a named parameter has no `argument`.
- An entry has no summary, no description, or no `returns` for a function with a result.
- A name in `see` or `status` does not exist, or a Zig signature is not in `src/`.
- A type, a constant, or a field of the header is not on the page [Use the C API](../docs/c-api.md).
- A public function of the Zig type `Map` is in no entry and not on the page [Use the Zig API](../docs/zig-api.md).
