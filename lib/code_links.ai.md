# code_links.rb

`CodeLinks#rewrite(text, at:)` turns code references in finding text into GitHub permalinks. `findings link` (`findings_link.rb`) runs it over `discussion`, `suggestion` and `reproduction_steps`, with each finding's `commit` as `at`.

## Rules that look like bugs but are not

- **Only unique matches link.** A reference that resolves to zero or several files stays plain text and goes in the report. A wrong link is worse than none.
- **Line numbers link only when the file is identical at the finding's commit and the head.** Past reviews cite lines at either commit, and the text never says which. In the 2026-11-20 backtest, choosing either commit gave wrong lines.
- **Link target sha:** the `--main` sha when the file's blob there equals its blob at `at`, otherwise `at`. It is never a branch name.
- **Path resolution order:**
  1. The exact path.
  2. A unique suffix (`...` matches one or more directories).
  3. For a bare file name: the one file the PR changed, else the one file of that name in the tree. Several changed files with that name make it ambiguous; it does not fall back.
- **Constants:** a backticked constant, or a bare one containing `::`. Bare CamelCase in prose is never linked (Noah's call). The constant's file goes `lib/` or `app/*/` first, then anywhere whose path ends in the namespace plus the name, so `Spree::Refund` cannot land on some other `refund.rb`. The file must contain a `class`/`module` line for the last segment.
- **Every link is checked on GitHub before it is written.** `findings link` asks the contents API once per commit and file for the blob sha and keeps the link only when it equals the blob read locally. A 404 (commit never pushed, or dropped after a force-push) gives `not on GitHub`; any other failure gives `could not check GitHub`. So with GitHub unreachable a run links nothing. `CodeLinks` without `check:` (its unit tests) skips this.
- **Not linked:** fenced code, existing links, URLs, and spans with other words in them. A second run changes nothing.

## Not done (layer 2 and later)

- Gem constants (`Faraday::ConnectionFailed`) via `Gemfile.lock`.
- Method references (`Foo#bar`).
- Plan: `~/.claude/plans/review-page-code-links/plan.md`.
