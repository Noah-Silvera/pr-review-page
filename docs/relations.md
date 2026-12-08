# Relations

The page's Related tab lists, for each file of the pull request, the files it calls, imports,
renders or is tested by. The plugin runs no analyser for this. A feed command of your own reads
the repository and prints the relations as JSON; `review-page relations <key>` runs it on the
review's checkout and the next build or page re-render shows the result.

Without a feed command, a page has no Related rows. Nothing else depends on it.

## Setting it up

```
review-page config set --repo owner/name relations.cmd <command> [<argument>...]
```

| Key | Default | Meaning |
|---|---|---|
| `relations.cmd` | empty | the feed command as a list of strings; empty makes `relations` refuse |
| `relations.timeout` | 900 | seconds one run may take; the whole process group is killed after that |
| `relations.gems_private` | `sidekiq-pro sidekiq-ent` | gems whose files are never put on the page; their rows still show |

`review-page relations <key>` needs a checkout at the pull request's head (`review-page checkout
up <key>`). It writes `relations.json` in the review's state directory and prints its path.

## The two calls

The command runs with only `PATH`, `HOME` and `LANG` in its environment, stdin closed.

1. `<command...> --identity` prints one line on stdout that changes whenever the feed's output
   could change for the same code: its version, its rules, its analysers. The plugin caches by
   the pull request head, its merge base and this identity, so a second `relations` run with the
   same three runs nothing more (`--force` runs anyway).
2. `<command...> <checkout dir> --changed <file> --out <file>` reads the repository at
   `<checkout dir>`, writes the JSON below to `--out` and exits 0. `--changed` names a file
   holding the pull request's paths, one per line; the feed may use it to do less work, and the
   plugin keeps only relations that start or end in one of those paths either way.

A non-zero exit, a timeout, or output that is not this JSON records the run as failed with the
last line of stderr as the reason, and `relations` exits 1.

## The output

```json
{
  "edges": [
    {
      "uri": "file:///work/shop/src/cart.js",
      "originSelectionRange": { "start": { "line": 0, "character": 9 }, "end": { "line": 0, "character": 14 } },
      "targetUri": "file:///work/shop/src/total.js",
      "targetRange": { "start": { "line": 0, "character": 0 }, "end": { "line": 0, "character": 0 } },
      "targetSelectionRange": { "start": { "line": 0, "character": 16 }, "end": { "line": 0, "character": 21 } },
      "rule": "js.import",
      "basis": "index",
      "source": "official"
    }
  ],
  "gems": { "source": "off" },
  "official": { "gaps": [] }
}
```

Each edge is an LSP `LocationLink` plus the document it was found in: `uri` and
`originSelectionRange` are the site, `targetUri` and `targetRange` the definition it points at.
URIs are absolute `file://` URIs and lines and characters are zero-based, as in LSP.

| Field | Required | Rule |
|---|---|---|
| `uri` | yes | a file inside the checkout |
| `originSelectionRange` | yes | the text at the site |
| `targetUri` | yes | a file inside the checkout, or inside one of `gems.dirs`; any other target is dropped and counted |
| `targetRange` | yes | its `start.line` is the line the row links to |
| `rule` | yes | what kind of relation it is; see the table below |
| `basis` | no | how sure the feed is. None, `index`, `convention`, `guess/receiver`, `guess/unique` and `lsp` count as sure; anything else (`guess`, `runtime`) shows the row as possible |
| `source` | no | `official` or `interim`; when present, the tab says how many rows came from each |

Edges inside one file are dropped, and edges with the same file pair and kind fold into one row
that counts them.

| `rule` | Shown as |
|---|---|
| `call`, `ruby.super`, `ruby.send`, `ruby.alias`, `rails.callback`, `rails.mailer_call`, `rails.job`, `js.call` | method |
| `ruby.const`, `vc.preview` | constant |
| `rails.factory`, `rails.factory_model` | factory |
| `rails.described_class` | tests |
| `rails.association` | association |
| `rails.render_partial` | partial |
| `rails.action_view`, `rails.render_view`, `rails.mailer_view`, `rails.layout` | renders |
| `vc.template` | template |
| `rails.route_helper`, `rails.route_action` | route |
| `rails.i18n` | i18n |
| `rails.config_key` | config |
| `js.import` | import |
| `js.extends` | extends |
| `stimulus.*` | stimulus |

A rule outside this table is counted in `relations.json`'s `unmapped` and not shown.

The other keys are optional:

- `gems`: `{source, dirs}`. `dirs` lists absolute directories of installed dependencies, so an
  edge into one becomes a row naming the gem (the directory's base name). `source: "failed"`
  with a `reason` shows a "Gem code: not used" tag.
- `js`: `{source, reason}`. `failed` is warned about and the rest is still used.
- `official.gaps`: notes on relations the feed knows it misses, kept in `relations.json`.
- `stats`: `{walk_errors, plugins}`, kept for display.

Files a row names outside the pull request are copied from the checkout into the page (up to
400,000 bytes a file and 12,000,000 in all, most-named first), so a tap on the row opens them.

## A worked example

`examples/relations.json` is a static feed output for a tiny JavaScript project, with its URIs
written under `file:///checkout/`. `examples/relations-from-file` is a feed command in plain
Ruby that serves such a file: it prints the file's digest as its identity and writes the file
with `file:///checkout/` swapped for the real checkout.

```
review-page config set --repo owner/name relations.cmd ruby /path/to/examples/relations-from-file /path/to/examples/relations.json
```

A real feed does the same with an analyser behind it: an LSP server, a code index or rules of
its own.
