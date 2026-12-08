# relations.rb, relations_command.rb, xref_relations.rb

The Related fold (`page/page.ai.md` § Related) lists, for each PR file, the files it relates to. The edges come from one of two sources:

- **xref**: `review-page relations <key>` (`relations_command.rb`) runs the relations feed command (`relations.cmd`) on the review's checkout and writes `relations.json` in the state dir. `xref_relations.rb` folds the feed's edges into the page's shape.
- **regex**: `Relations.edges(review_data)` (`relations.rb`), from the head texts already in `review-data.json` (`head.files` + `blobs`). PR-local only. Its rows only ever join xref rows as possible ones (`basis: regex`); a page with no fitting xref output gets no relations.

`Build#run` stores the chosen edges as `review_data['relations']` and the choice as `review_data['relations_source']`; `Commands.publish_page` (`publish --replace --page-only`) does the same again, so a page-only re-render brings rule changes and a newer `relations.json` to existing pages.

## relations command

The review page runs no analyser itself: `relations.cmd` (a strings list, default empty) names an external feed command and the page runs it and consumes its output. The contract for that command is `docs/relations.md`; `examples/relations-from-file` serves `examples/relations.json` and `test/relations_example_test.rb` runs it. The analysers live behind that command, with their own flags (the framework-relations command of the framework-marketplace plugin).

- **Refuses** (exit 1) when `relations.cmd` is empty (`relations.cmd is not set: point it at a relations feed command (config set --repo relations.cmd ...)`), without a recorded checkout (`checkout up` first), or when the checkout's head is not the pull request's head now.
- **Scope**: the feed reads the whole repository at the head; an edge is kept when its from or to file is one of the PR's files (`pulls/<n>/files`). Edges inside one file are dropped.
- **Identity**: `<cmd...> --identity` runs first (same scrubbed env, timeout and process-group kill as the run, stdout captured); its stripped stdout is the feed's identity (the version and content of its analysers, as it sees fit). A failure of that run is a run failure (below), written with the head and merge base known so far.
- **Cache key**: `head_sha`, `merge_base` and `digest`, the SHA256 of JSON `[cmd, identity, gems_private, timeout]`. A second run with the same key prints the path and runs nothing (the identity call still runs); `--force` runs anyway. A changed analyser changes the identity, so it reruns by itself.
- **Version**: the cache is written with `version: 4`; the cache hit needs `version == 4`, so older folds are rebuilt. Versions 2 and 3 still render (`Relations.sourced` accepts 2, 3 and 4); 2 has no gem rows.
- **Run**: `<cmd...> <checkout dir> --changed <tmp file listing the PR's paths> --out <tmp file>` with only `PATH`, `HOME` and `LANG` in the environment (`unsetenv_others`); a timeout (`relations.timeout`, default 900 s) kills its whole process group.
- **Coworkers** set `relations.cmd` to the launcher `framework-relations setup` writes (`<cache>/bin/framework-relations`, which finds the installed framework-marketplace plugin by itself, so plugin updates do not break the setting); see `lib/framework-relations/README.ai.md`.
- **Feed output**: `{edges: [...], stats: {walk_errors, plugins}, js: {...}, gems: {source, paths, missing, dirs: [absolute gem dirs]}, official: {..., gaps: [...]}}`. `official.gaps` is the list of notes on relations the feed is known to miss (`{id, groups, ext, text, fix, state}`); `relations_command.rb` keeps it in `relations.json` as `gaps` (`[]` without an official leg). Each edge is an LSP `LocationLink` plus the site's document: `uri` and `originSelectionRange` (the site), `targetUri`, `targetRange` and `targetSelectionRange`, as `file://` URIs with zero-based lines and characters, plus `rule` (the kind), `basis` (the old `via`) and `source` (`interim` or `official`). `lsp_rows.rb` turns each row back into the fold's `{from: {path, line, col, end_col}, to: {path, line[, gem]}, kind, via, source}`: a path inside the checkout is made relative; a target inside a `gems.dirs` entry (the longest match) gets `gem: <dir basename>`; any other row is dropped and counted in `relations.json`'s `dropped`. A missing `js` or `gems` is `{source: "off"}`; `gems.dirs` is used for the run and left out of `relations.json`, since `relations_source` carries `gems` into the published page data.
- **Failure**: a command that cannot start, a timeout, a non-zero exit, or output that is not JSON or has no `edges` Array writes `{source: "failed", reason}` with the same key and exits 1. The reason is the last non-empty stderr line (cut at 200) plus ` (exit N)`, or `exited N` with no stderr. A failure is never a cache hit.
- **JavaScript**: the feed's `js` is kept as `relations.json`'s `js` (`{source: "off"}`, `{source: "js-xref", edges: <count>}` or `{source: "failed", reason}`). A `failed` js warns `js-xref: <reason>` on stderr, still writes the cache and exits 0. A `relations.json` without `js`, or with `js.source` `failed`, is not a hit.
- **Gems**: the feed's `gems` is kept as `relations.json`'s `gems`; a `relations.json` without `gems`, or with `gems.source` `failed`, is not a hit. The page shows an amber "Gem code: not used" tag only for `failed`.
- **Manifest imports**: a `js.import` edge whose target is `package.json` is kept only when its `to.line` is a line the PR added or changed in the root `package.json` (head-side lines from that file's `patch` in `pulls/<n>/files`, `added_lines`); other kinds and targets are untouched. The `js` hash gains `manifest_dropped: <count>` when `js.source` is `js-xref` (`edges` stays the feed's unfiltered count). Why: js-xref resolves every bare npm specifier to its dependency line, so a PR touching `package.json` would otherwise show every npm import in the app as an "Imported by" row.
- **Outside files**: after the fold, every path in a folded edge (from or to) that is not a PR file is read from the checkout and written as its own text file, `rel-<first 16 hex of SHA256(text)>.txt`, into `<state dir>/related-files/` (a fresh tmp dir swapped in, so a rerun replaces the old files). `relations.json` gets `outside: { path => file name }`. Candidates are ordered by how many folded edges name them (most first), then path; a file that cannot be read or is over 400,000 bytes is skipped, and adding stops before the running total passes 12,000,000 bytes (the site allows 20 MB a request, review-data can be 2.5 MB). The file names are flat and within the site's file-name rule. They stay out of `review-data.json` (one PR's outside files were 4.6 MB, twice its largest review-data): the page fetches one only when its row is tapped. A `relations.json` without an `outside` key is not a hit.
- **Gem files**: a gem row's file is written like an outside file (same dir, naming, per-file and total budget, most-named first) under the key `gem:<gem dir basename>/<path>`, read from the dir in the feed's `gems.dirs` whose basename is `<gem>`. A gem whose name (the basename up to the first `-` followed by a digit, so git-sourced dirs like `name-1.2.3-abc123` match too) is in `relations.gems_private` (default `sidekiq-pro`, `sidekiq-ent`; part of the digest) is never written: its rows stay, the page shows them unopenable.
- **Source on rows**: when any input edge of a folded row carries `source`, the row gets `source`: `official` if any of its sites is official, else `interim`. No input edge with a `source` means no `source` on rows. The Related tab shows, per section (label group), `<n> from Ruby LSP · <m> from our rules`, counted over the section's rows; nothing when no row has a source (`relSourceCount` in `page/index.html`).
- About 45 s on a large Rails app.

## Kind mapping (xref)

| Analyser kind | Fold kind |
|---|---|
| `call`, `ruby.super`, `ruby.send`, `ruby.alias`, `rails.callback`, `rails.mailer_call`, `rails.job` | method |
| `ruby.const`, `vc.preview` | constant |
| `rails.factory`, `rails.factory_model` | factory |
| `rails.described_class` | tests |
| `rails.association` | association |
| `rails.render_partial` | partial |
| `rails.action_view`, `rails.render_view`, `rails.mailer_view`, `rails.layout` | renders |
| `vc.template` | template |
| `stimulus.*` | stimulus |
| `rails.route_helper`, `rails.route_action` | route |
| `rails.i18n` | i18n |
| `rails.config_key` | config |
| `js.import` | import |
| `js.call` | method |
| `js.extends` | extends |

- **Verified or possible**: an analyser edge is verified when `via` is `index`, `convention`, `guess/receiver` or `guess/unique` (or missing); any other `guess` value and `runtime` are possible. The two guess rules were admitted 2026-11-30 after each scored at most 5% wrong on the call oracle (`guess/receiver` 667 right / 7 wrong, `guess/unique` 183 / 6) and had no wrong site on the holdout; a new guess rule stays possible until it is measured the same way. Guess edges were dropped until 2026-11-28; Noah wants them shown beside verified rows, marked as possible.
- A kind not in the table is counted in `relations.json`'s `unmapped` and left out, so a new analyser kind shows up there before it shows on a page.
- **Gem edges**: an edge whose `to` has `gem` is kept only when its from file is a PR file, and groups per (from, gem, to path, kind), never with a project row of the same path. The row is `to: {gem, path, line}`, always `sure: false, basis: 'gem'` whatever its `via`; line, `why` and `count` from all its sites. It sorts with the gem folded into the to-part (`<gem>/<path>`).
- One row per (from, to, kind): the first site by line and column gives the lines and `why` (that from line, stripped, cut at 120 characters); `count` is the number of sites. A group with any verified site is `sure: true` and its line, `why` and `count` come from the verified sites only (possible sites fold in silently); a group with only possible sites is `sure: false` with `basis` `runtime` (any runtime site) or `guess`, and uses all its sites.

## Source

`Relations.sourced(data, cache, previous)` picks, in order:

1. `relations.json` with `source: "xref"` whose head and merge base match the page's;
2. on a re-render, the stored xref edges when the stored page is at the same head;
3. no relations (`[]`, source `none`, so the page has no Related tab), with the reason kept in `relations_source`: `review-page relations was not run for this review` (no file), the failed run's own reason (a failure at this head), or `relations.json is for <sha>, the page is at <sha>`, or `relations.json was written by an older review-page: run relations again with --force` (version not 2, 3 or 4).

On path 1 the cache's rows are joined by regex rows for any (from, to, kind) the cache has no row for, each `sure: false, basis: regex`, sorted like `edges`. Path 2 keeps the stored list as it was.

`relations_source` keeps `head_sha`, `built_at`, `plugins`, `walk_errors`, `outside`, `js`, `gems` and `gaps` for xref, `reason` for none.

The Related pane ends with a "May be missing from this tab" block (`relGaps`) listing the `relations_source.gaps` notes whose `ext` matches the file's extension (`relGapNotes`): the groups the gap affects, its general sentence, and `Fix: <repo>#<n> ↗ · <state>` linking the first upstream item (only an `https://` link; else the state, or `none filed`). No notes for the file, no block. A missing group is named only here, never as an empty group. Tests: `test/page_related_test.rb`, the `relatedGaps` browser scenario.

The page shows `JavaScript links: text search only` (an amber `rel-tag` button in the Related header; a tap or click toggles a `rel-detail` paragraph under the header with "The JavaScript analyser did not run: <reason>", so the reason is readable on a phone) when `relations_source.js.source` is `failed`; `off` and a missing `js` show nothing. `guess/js-unique` is not in the verified list, so those JS call rows are possible until measured.

Publishing (`publish` and `publish_page`, through `Relations.with_outside_files`) adds each file named in `relations_source.outside` that exists in `<state dir>/related-files/` to the page's files; a name whose file is missing is dropped from the map first, so the page never points at a file it lacks. `publish_page` replaces the page, which deletes every page file not sent, so it sends them every time.

## Shape

One edge per (from path, to path, kind), sorted by from, to, kind:
`{ from: {path, line}, to: {path, line}, kind, why, sure, count }` (`to` also has `gem`, the gem dir basename, on a gem row), plus `basis` (`guess`, `runtime`, `regex` or `gem`) on rows with `sure: false` that come from the analyser or the regex merge. Lines are head lines. `why` is the first matching from line, stripped, cut at 120 characters; `count` is how many from lines matched. Whole-file kinds (`renders`, `template`, `tests`) have no from line and a short reason as `why`. Regex edges join two PR files; xref edges may reach a file outside the PR, which the page opens from its own page file (see Outside files).

## Regex rules that look like bugs but are not

- **Regex, not a parser, on purpose.** It is the fallback that needs nothing installed. Nothing is loaded, evaluated or run.
- **A name defined in more than one PR file links nothing.** `module Spree` reopened in five files is a namespace, not a target; a method name defined twice (a `def`, an association, `scope`, `attr_*`, `delegate`) is ambiguous. Unique or nothing, like code links.
- **`constant` and `method` scan code only.** String contents and comments are blanked first, and in ERB only the Ruby inside `<% %>` is read, so `it 'requires an FAQ heading'` is not a use of `FAQ`. The convention kinds (`association`, `factory`, `partial`, `stimulus`, `route`, `i18n`) read the raw line because their target is in a string or symbol.
- **`method` edges are guesses** (`sure: false`): Ruby cannot say which class a receiver is. A method name needs an `_` or a trailing `?`/`!` and five characters. Local assignments, block parameters, hash keys and symbols are not calls.
- **A class line's own name is not a reference.** Only the superclass after `<` is scanned.
- **Associations and factories match by name.** `has_one :product_faq` finds `ProductFAQ` because both reduce to `productfaq` (singular, lower case, no underscores); `class_name:`/`class:` win when given. That is how acronym classes match without Rails inflections.
- **A qualified constant needs a qualified match.** `Stripe::Customer` links a PR class only when a definition's full name equals it or ends with `::Stripe::Customer`; the last-segment fallback is for bare names (`Customer`).
- **Plurals try singulars in order** (`ies` to `y`, minus `es`, minus `s`, unchanged); the first that reduces to exactly one PR class wins, so `boxes`, `responses` and `categories` resolve.
- **YAML block scalars and merge keys are not keys.** Lines under a `|`/`>` value are text, and `<<:` registers nothing. `@ivar` and `@@cvar` are not method calls.
- **Ambiguous conventions link nothing.** A route resource matching two controllers or a spec path matching two files gives no edge.

## Known gaps

- Computed at the head only: on an older commit's file the from line may differ from what is on screen (S2).
- No `%w[]`, heredoc or regex literal awareness; multi-line ERB tags are read line by line.
- Regex: deface overrides, gem classes and anything outside the PR are not related.
- xref: lines are head lines too, and a long file can list hundreds of rows (a factory file on one PR: 326); how the fold shows long lists waits on a mock round.
