# code_links.rb

`CodeLinks#rewrite(text, at:)` turns code references in finding text into GitHub permalinks. `findings link` (`findings_link.rb`) runs it over `discussion`, `suggestion` and `reproduction_steps`, with each finding's `commit` as `at`.

## Rules that look like bugs but are not

- **Only unique matches link.** A reference that resolves to zero or several files stays plain text and goes in the report. A wrong link is worse than none.
- **Line numbers in a file that differs between commits link only when the sentence settles the version.** The candidates are the finding commit, its parent and the head; past reviews cite lines at any of them and seldom say which. In order:
  1. A sha in the same sentence (`<sha>^` for its parent) that names exactly one candidate version wins. A sha naming a commit that is not a candidate counts for nothing.
  2. If the cited lines read the same in every version, the link goes to the finding commit.
  3. Otherwise a backticked identifier (3+ characters, not a keyword) in the sentence must appear in the cited lines of exactly one version.
  Anything else is `version unclear`. A sentence ends at `.`, `!` or `?` before whitespace and never spans lines, so a sha or identifier in the next sentence does not count. A file identical at the finding commit and the head skips all of this.
- **Short references** (`:40`, `:44-50`, `.html.erb:19`, `line 68`, `lines 22-28`, `template line 15`) have no file name, so the file is chosen from candidates: every file named in the same paragraph (a blank line ends it; a file only counts when it resolves to one path, linked or not, and a markdown link whose label is a path counts too, so a second run sees the same files) plus the finding's own file (`file:`; a thread's anchor `path`). `.ext:` keeps candidates ending in that extension, `template` keeps view templates.
  - With a backticked name in the sentence, the link goes to the one candidate whose cited lines contain it, even when there is only one candidate. Without one, it links only when there is a single candidate.
  - Otherwise `file unclear`, or `no file named` when nothing qualifies. The chosen file then goes through the version rules above.
  - "Last file named in the paragraph" was tried first and linked the wrong file on #11466, where a paragraph names the slider template and then cites the finding's own `player_controller.js` by line.
  - A bare number with no `:` or `line` word is never a reference.
- **Repro spec paths.** A path in no candidate tree is looked up in the PR's local repro records, only when there is a `--key` (`FindingsLink.repro_data`). One record's published entries containing it link at that record's latest entry sha (never main), with lines checked against that blob and the GitHub check as usual. Two records give `ambiguous`, a spec only in an unpublished repro gives `unpublished repro`, and a published commit missing from the local git dir gives `repro commit missing`. A repro-only path does not count as a named file for short references.
- **Link target sha:** the `--main` sha when the file's blob there equals its blob at `at`, otherwise `at`. It is never a branch name.
- **Path resolution order:**
  1. The exact path.
  2. A unique suffix (`...` matches one or more directories).
  3. For a bare file name: the one file the PR changed, else the one file of that name in the tree. Several changed files with that name make it ambiguous; it does not fall back.
- **Constants:** a backticked constant, or a bare one containing `::`. The constant's file goes `lib/` or `app/*/` first, then anywhere whose path ends in the namespace plus the name, so `Spree::Refund` cannot land on some other `refund.rb`. The file must contain a `class`/`module` line for the last segment.
- **Definitions** link to their line at the finding commit, found by searching (one `git grep` per kind and commit), so they need no version guess:
  - `Class#meth` / `Class.meth` (`.` means `def self.meth` or a `def` inside `class << self`), in the class's file. Exactly one `def` links. A bare `A::B.meth` whose method is not in the repo (`.new`, `.call`, inherited, gem methods) links the class `A::B` as before, with `.meth` outside the link.
  - `` `#meth` `` uses the one class named in the same sentence.
  - `Class::CONST` (ALL CAPS) is the `CONST =` line in the class's file; a bare `` `CONST` `` needs exactly one assignment under `app/` or `lib/`.
  - A backticked `snake_case` name (with `_`, or ending `?`/`!`) links to its one `def` in the finding's file or the PR's changed Ruby files. No `def` is silent, since most such words are not methods.
  - Bare CamelCase in prose (two humps or more, Noah's call 2026-11-20) links only when exactly one Ruby `class`/`module` defines it; otherwise it is silent, so `MediaRecorder` or `GitHub` produce nothing.
  - A bare single-segment `Foo.bar` whose class is unknown is silent too (`Rails.logger`, `Time.now`).
- **Every link is checked on GitHub before it is written.** `findings link` asks the contents API once per commit and file for the blob sha and keeps the link only when it equals the blob read locally. A 404 (commit never pushed, or dropped after a force-push) gives `not on GitHub`; any other failure gives `could not check GitHub`. So with GitHub unreachable a run links nothing. `CodeLinks` without `check:` (its unit tests) skips this.
- **Not linked:** fenced code, existing links, URLs, and spans with other words in them. A second run changes nothing.

## Gem constants (`gem_links.rb`, `gem_index.rb`, `gem_sources.rb`)

- **Only a fallback.** A `::` constant that the repository does not define, with a `Gemfile.lock` at the finding's commit, goes to `GemLinks#resolve`; nothing the repository links changes.
- **The defining gem comes from the gems, not from names or config.** Every public gem in the lockfile is indexed once per name and version (full constant name → file and line). That is how `Spree::Refund` finds solidus_core with no mapping. Rubygems gems come from their `.gem`, `GIT` gems from the GitHub tarball at their lockfile revision.
- **Archives are data.** They are streamed through `TarReader` and never extracted or run. Only the index is cached, as JSON under `$XDG_CACHE_HOME/pr-review-page/gems/`. Names, versions and repos with `..` or odd characters are never fetched, because they become URLs and cache paths.
- **The link line comes from GitHub.** A rubygems gem links at the commit of tag `v<version>` (else `<version>`) in the repo its `source_code_uri`/`homepage_uri` names. The line is found by indexing that GitHub tree, so a monorepo path (`core/app/models/spree/refund.rb`) needs no mapping. A `GIT` gem links at its lockfile revision.
- **Unique or nothing.** Several definitions resolve to the conventionally named file only when exactly one is.
- **Failures cost links, never the run.**
  - Reasons: `no public source` (a private remote such as Sidekiq Enterprise), `no GitHub source`, `no tag`, `not on GitHub at <tag>`, `could not fetch <gem>`.
  - Fetch failures are never cached, so the next run retries.
  - The GitHub blob check applies to gem links too, against the gem's repo.

## Page mode and other callers (`findings_link.rb`)

- **`findings link --key K --page` rewrites live docs.** It covers:
  - findings: the six text fields
  - threads: only the messages with `who == 'claude'`, linked at the anchor commit
  - assess docs: `evidence` and, on old pages only, a `draft_reply`, linked at the head
- **Docs it never touches:**
  - findings written by the reviewer or imported from GitHub
  - finalized findings
  - findings whose `gh` doc is `posted`
  - assess docs whose `gh_reply` is `posted`
- **Pending findings are linked on purpose.** The next private sync pushes the new `body` to GitHub (`update_comment`).
- **Writes use `if_version` and never retry.** A conflict is reported and that doc is skipped. Re-reading and overwriting could clobber a reviewer's edit.
- **`answer` and `round record` link their text through `FindingsLink.linker`.** Any failure prints `not linked: <reason>` and writes the text as it was. Linking must never block an answer or a round. Round links run after the local-terms check, so the terms are checked on the text before linking.
- **The git directory** comes from the recorded checkout (`git rev-parse --git-common-dir`, or `jj git root` with `--ignore-working-copy` so a stale workspace still answers). When that folder is gone or has neither, the repository's `local_dir` (or the clone the command runs in) is used instead.

## The code behind a link (`build.rb` refs, the page's Code tab)

- **`review-data.json` carries `refs`**, keyed by the exact link URL: `{ path, sha, blob, start, end }`. The file text sits in `blobs` under `<sha>:<path>`. A link with no `#L` stores `start: null`, and the page shows the whole file.
- **Only links into the PR's own repo get an entry.** Gem and framework links (another repo) and links whose file fails to fetch open GitHub as plain links. A link that cannot be read (a bad `%` escape, a directory, a GitHub error) gets no entry and never fails the build. Trailing `.,;:` and backticks are not part of the path.
- **Fields scanned:** `explanation`, `suggestion`, `impact`, `reproduction_steps`, `root_cause`. A link is pinned to a commit, so a rebuild carries a stored ref and its blob forward without fetching.
- **Referenced code is never checked for local terms.** It is the repo's code, not text the page wrote.
- **The page opens a ref through one delegated click handler** on `.plain a[href]`: a stored link opens the Code tab, and anything else, a modifier-key click or the phone layout, follows the link as usual.
