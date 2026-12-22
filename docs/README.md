# The docs of charttable

This folder is the source of the docs site of charttable. [Flight Manual](https://beetlebug.org/flight-manual/) builds the site from `site.fm` at the top of the repository.

## The folders

| Folder | Description |
|---|---|
| `docs/` | The pages of the site, with their pictures in `docs/img/`. `site.fm` gives the order of the menu, the path, and the label of each page. |
| `reference/` | The reference: one entry for each function of the C API. [reference/README.md](reference/README.md) gives the format. |
| `fm/` | The style of the site, and the plugin that makes the pages of the reference. |

## Build the site

Get the `flight-manual` program from the [releases of Flight Manual](https://github.com/beetlebugorg/flight-manual/releases). The docs workflow (`.github/workflows/docs.yml`) names the version. Run these commands from the top of the repository:

```sh
scripts/docs-check.sh
tclsh tools/check-reference.tcl
flight-manual build -strict _site
```

`flight-manual serve` builds the site in memory, serves it, and builds it again after each change.

## Write a page

[WRITING.md](../WRITING.md) has the rules of the text. These rules are for the site:

- Write no number in a heading, such as `## 1. Build`: the site numbers the headings. `scripts/docs-check.sh` fails on such a heading.
- Link a page with its Markdown file, such as `[Installation](installation.md)`. Link a page of the reference with its full URL, such as `https://beetlebug.org/charttable/reference/charttable_open/`.
- Check each fact against the code, and run each command.
- Give each picture a credit for its data, and use only data whose license permits it.
- Add a new page to the list `pages` of `site.fm`.
