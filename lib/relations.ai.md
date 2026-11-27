# relations.rb

`Relations.edges(review_data)` works out how the PR's own files relate, from the head texts already in `review-data.json` (`head.files` + `blobs`). `Build#run` stores the result as `review_data['relations']`; `Commands.publish_page` (`publish --replace --page-only`) recomputes it and puts it back, so a page-only re-render brings rule changes to existing pages. The page draws it as the Related fold (`page/page.ai.md` § Related).

## Source

`Relations.sourced(data, cache, previous)` picks the edges: the state dir's `relations.json` (xref, written by `relations_command.rb`) when its head and merge base match the page's; else the stored xref edges of the same head on a re-render; else regex with a stated reason. Build and `publish_page` store the choice as `review_data['relations_source']`; the Related fold shows it.

## Shape

One edge per (from path, to path, kind), sorted by from, to, kind:
`{ from: {path, line}, to: {path, line}, kind, why, sure, count }`. Lines are head lines. `why` is the first matching from line, stripped, cut at 120 characters; `count` is how many from lines matched. Whole-file kinds (`renders`, `template`, `tests`) have no from line and a short reason as `why`. Edges with no `scope` are PR-local; a repo-wide layer adds `scope` and `at`.

## Rules that look like bugs but are not

- **Regex, not a parser, on purpose.** Layer 1 of the relations work; which analyser a repo-wide layer uses is decided by the static-analysis lab. Nothing is loaded, evaluated or run.
- **A name defined in more than one PR file links nothing.** `module Spree` reopened in five files is a namespace, not a target; a method name defined twice (a `def`, an association, `scope`, `attr_*`, `delegate`) is ambiguous. Unique or nothing, like code links.
- **`constant` and `method` scan code only.** String contents and comments are blanked first, and in ERB only the Ruby inside `<% %>` is read, so `it 'requires an FAQ heading'` is not a use of `FAQ`. The convention kinds (`association`, `factory`, `partial`, `stimulus`, `route`, `i18n`) read the raw line because their target is in a string or symbol.
- **`method` edges are guesses** (`sure: false`): Ruby cannot say which class a receiver is. A method name needs an `_` or a trailing `?`/`!` and five characters. Local assignments, block parameters, hash keys and symbols are not calls.
- **A class line's own name is not a reference.** Only the superclass after `<` is scanned.
- **Associations and factories match by name.** `has_one :product_faq` finds `ProductFAQ` because both reduce to `productfaq` (singular, lower case, no underscores); `class_name:`/`class:` win when given. That is how acronym classes match without Rails inflections.
- **A qualified constant needs a qualified match.** `Stripe::Customer` links a PR class only when a definition's full name equals it or ends with `::Stripe::Customer`; the last-segment fallback is for bare names (`Customer`).
- **Plurals try singulars in order** (`ies` to `y`, minus `es`, minus `s`, unchanged); the first that reduces to exactly one PR class wins, so `boxes`, `responses` and `categories` resolve.
- **YAML block scalars and merge keys are not keys.** Lines under a `|`/`>` value are text, and `<<:` registers nothing. `@ivar` and `@@cvar` are not method calls.
- **Ambiguous conventions link nothing.** A route resource matching two controllers or a spec path matching two files gives no edge.

## Known gaps (layer 1 shortcuts)

- Computed at the head only: on an older commit's file the from line may differ from what is on screen (S2).
- No `%w[]`, heredoc or regex literal awareness; multi-line ERB tags are read line by line.
- Deface overrides, gem classes and anything outside the PR are not related (later layers).
