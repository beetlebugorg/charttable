# Writing

These rules apply to commit messages, code comments, issues, and the docs (`README.md`, `DESIGN.md`).

Say what changed and why. Leave out summaries of the work, reflection on it, and statements of its significance.

## Write for a reader who was not there

A title, a message, an issue, or a page must make sense to a person who has not seen the work. This comes before every other rule here. When a short sentence is not clear, write a longer one.

- **A title says what was wrong or what is new, and where.** A person who reads only the title knows what changed.
- **Name a thing as a user knows it.** The name of a function or of a test goes in the body.
- **Do not hide the subject behind a small verb.** Titles that start with Give, Take, Put, Keep, or Let often say nothing. Fix, Add, Remove, Show, and Speed up say more.
- **Before you publish, read the title alone.** If it is a riddle, write it again.

| Not clear | Clear |
|---|---|
| Take a buoy for the Lab test of a changed picture | Fix a Lab test that no longer saw the picture change |
| Give the handle of a gone widget to the next one | Reuse the handles of deleted widgets, so that long runs do not stop |
| Show the press of a tap between two steps | Fix quick taps that a game missed |

## Avoid these constructions

- Reversals: "Pinned, not changed." State the thing and drop the contrast.
- Dramatic negatives: "And ran nothing."
- Aphorisms and figures of speech.
- Fragments for emphasis. Write the full sentence.
- Personified subjects: "The fix buys us."
- Filler verbs: carries, takes, brings, lands, sits. Use has, is, or goes in. "Land" is correct only for the lander (PROCESS.md).
- Editorial asides: "Worth noting."
- Lists of three built for rhythm.
- Human verbs for code. Code does not know, say, want, decide, or refuse. Name the mechanism.

## Voice

Use US English. Use present tense for what the code does and past tense for what it did. Keep sentences short and active, with one idea in each. Do not use em dashes. Do not join two clauses with a semicolon for effect.

The docs read standalone. Write present-tense statements of what charttable does. Do not compare with an earlier version: no "now supports" and no "anymore". In the docs, do not use the words "fallible", "seam", or "plain language". Write "call that can fail".

## Names

Use one name for one thing. The project uses these names (DESIGN.md):

| Name | Meaning |
|---|---|
| map | The object that a host drives: a style, its sources, a camera, and the scene. A handle of the C API is one map. |
| style | The MapLibre style JSON. Its layers, sources, sprite, and glyphs follow the published spec. |
| layer | One entry of the style's `layers`. Do not call it a "rule" or a "pass". |
| source | A style source, bound to a place that gives tiles: a pmtiles archive or a host provider. |
| tile | One decoded vector or raster tile of a source. |
| feature | One feature of a vector tile. |
| scene | What one build makes from the tiles: the vertices, the ranges, and the quads that a GPU backend draws. |
| build | The step that makes a scene from the style and the tiles. |
| backend | One GPU API: Metal, Vulkan, D3D12, or OpenGL ES. |
| surface | The window or view that a backend draws into. |
| query | What the style draws at one point, with no surface. |
| conformance | The score of the expression fixtures of the style spec. |
| the implementer | The agent or person that writes the code of a task. |
| the reviewer | The agent or person that checks the work. |

Do not name an AI model or an AI vendor in the repository.

## Commands in the docs

- A command, a function, or an option in a sentence is code: `zig build shared`, `charttable_open`, `-Dgpu`.
- A placeholder is in capitals: TARGET, OUT.
- A command line of the shell is a `sh` block with no prompt.
- A command line with its output is a `console` block. Each command starts with `$ `, and each other line is output.
- A note is an alert: `> [!NOTE]` for a fact to know, `> [!WARNING]` for a risk. Do not use `**Note:**` or other labels.

## Code comments

- Describe the design in the comment. Do not refer to a file of `specs/`: that folder is not in git.
- Do not write a path of one machine.

## Commit messages

Keep the subject under 72 characters. Wrap the body at 72. Give what changed and the one fact a reviewer needs. The last line is `Agent: NAME (ROLE)`, for the agent that made the change. Add no other attribution trailers, no session links, and no references to ignored paths.

## Before you publish

Search for these strings. Justify or remove each hit: `—`, `, not `, `nothing`, `would`, `carries`, `takes`, `worth`, `which is`.

## Scope

Do what the task asks. Ask before you fix an adjacent problem.

## Claims

Write only facts that you checked. If you cannot check a fact, say so in the sentence. Give each number with the command that measured it. A number of five or more digits, and a round number such as 1,000, uses commas between groups of three digits (37,413), never spaces.
