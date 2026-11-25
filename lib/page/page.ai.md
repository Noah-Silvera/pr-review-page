# page/index.html

The review page: one file of vanilla JS. `h()` builds elements, the global `S` holds view state, hash routes pick the view (`#finding-<id>`, `#commit-<n>`, `#review`, `#to-check`, `#changes-…`, `#round-<n>`), and `render()` rebuilds the whole app on every change, restoring typed text and focus by element id.

## The shell

`render()` builds `.shell` → `topBar()` + `.body`, and `.body` holds the slim left bar, `sidebar()`, the drawer scrim, `.main` (the centre) and `aside.rslot` (the right panel slot, collapsed when empty).

| Width | Left column | Right panel (finding view) |
|---|---|---|
| under 600 (phone) | drawer over the page | none: the hunk around the finding and the questions stay inline |
| 600–1023 | drawer | inline under the finding, no fold |
| 1024–1309 | drawer | docked right, 440 px (`--rw`), folds |
| 1310–1599 | docked 300 px (`--lw`), folds | docked 520 px |
| from 1600 | docked 320 px | docked 640 px |

`panelMode()` returns `phone`, `inline` or `dock`; `render()` re-runs when the 600 or 1024 breakpoint is crossed, so the panel moves without a reload. On the PR page the right slot holds the send panel instead (below). To check, Pushes, round and changes pages render in the centre with their old insides.

## The PR page

`reviewView()` is the landing page: `#review`, the bare URL and any unknown hash. `outcomeBucket(f)` sorts `ownOutcomes()`, the reviewer's own findings (not `theirs`) other than ruled-out candidates, into review / posted / parked / dropped / open; the outcome bar and the top bar's n/m both count with it, so they always agree. Your review lists To decide, In your review, Posting on its own, Leaving, Replies and Parked, then the closed fold "Ruled out by Claude" (open state in `S.ruledOpen`, per viewer for the page load, so it stays open through a Restore).

`ruledOut(f)` is a candidate Claude checked and dropped while reviewing (`build.rb` `dropped_doc`): decision `dropped`, a `reason`, no `commit`, not from GitHub, and no `dropped_at`. Only that path writes `reason`; the reviewer's Dismiss writes `dropped_at`, so a candidate restored and dismissed again counts as theirs. The left column (`sideComments`) and To check (`toCheckGroups`) skip candidates too; the fold and the commit page's dropped fold share `droppedList()`.

The send panel holds Summary (`#r-summary`), the Comment / Approve / Block switch, "Copy prompt: Post review", "Copy prompt: Sync as pending", the count line and the after-copy line. In `dock` it is `rightPanel` as `.pr-send`, which is not `.rpanel`, so the right fold never hides it and `render()` adds no `.rslim` for it; below 1024 the summary card follows the lists and the switch and buttons are a sticky `.abar.sendbar`. A button starts `navigator.clipboard.writeText` inside the click (a phone drops the copy after an `await`), then writes `review/submit`: Post `{want: 'submitted', event, body, requested_at, finding_ids}`, Pending `{want: 'none'}`. A refused copy falls back to `S.promptFallback`. Nothing locks after a copy; Post reads "Copied" until sync handles that `requested_at`.

`postPrompt()` and `pendingPrompt()` are pure (`test/page_send_prompt_test.rb`). The Post prompt is the reviewer's go for exactly what it names: event, comment and reply counts, findings posted on their own, and the unproven ids that become `--allow-unproven`; the skill posts only when the sync preview matches it. Change the wording together with `skills/review-page/SKILL.md` § "Prompts pasted from the page".

## The commit page

`commitView()` opens on an overview: title, `sha ↗ · n files · +a −d`, the commit message fold, Claude's read (`.ov-read`), then `.ov` blocks Findings, External findings and Files. The finding rows are filled inside the loop that already places findings on the commit, and handled state comes from `f.resolved` / `g.resolved` / `f.done_at`, not `stateOf` (which walks replies per finding). `+a −d` counts `+`/`-` lines of each `file.patch`; a file with no patch shows "—" and is left out of the total. One file's diff sits in the side panel (`#c-panel`, below the overview from 600 to 1023 px): `S.cfile[sha]` holds the open path, `commitFileDefault(c, onFile)` (pure, `test/page_diff_test.rb`) picks the first file with a finding, else the first file. A Files row (`aria-current` on the open one) or a left-column file button calls `pickFile(c, path)`, which below 1024 scrolls to the panel and focuses its heading. The panel is one region headed by the path, without tabs (S21): the Changes / Whole file switch, File at commit, Viewed, the file's outdated cards, `fileDiff` with the findings as cards and the threads at their placed lines, and Next file. A range tab keeps its old body in the centre and shows no panel. Phones get no panel: the page ends with a "Read the diff" bar, and Files rows, left-column files and the finding page's "Read the whole diff" link open the file route `#commit-<i>/file-<k>` (or `#rewritten-<sha>/file-<k>`, k from 1). `splitFile(route)` (pure, tested) splits it before the router reads the commit; `fileView()` draws the file page: back, the file name, "File k of n · commit i · m findings", the diff with cards, Next file. On a wider screen the same route opens that file in the panel.

## The left column

`sidebar(active)` opens only `active.commit` (`nav.commit` from `render()`: the commit on screen or the one holding the finding on screen; null on Your review, To check, Pushes, round and changes pages). The open commit lists Findings (items without `who`, plus questions), External findings (items with `who`) and Files; each findings section keeps the "n done" fold, keyed by the commit sha and `<sha>:ext` in `handledOpen()`. A file row on another page sets `S.cfile` for that commit and changes the hash. Every other commit is one row with up to three marks from `firstDots` (first distinct kind icon, or author, of its not-done items). Every list draws a finding through `kindMark(markOf(f))`: an avatar (`avatar()`, initial in the author's `humanHue`, a bot glyph for bots) for a GitHub comment, else the icon `kindIcon(label, blocking)` names, where blocking beats the label. `generated(path)` marks cassettes, lockfiles, `db/schema.rb`, `db/structure.sql` and `*.min.js` with the box icon and "(generated)" in the file lists. `svgIcon` parses each name, size and class once and clones it after that. `crumbs()` shows only the trail inside the PR, with its To check link only when something is to check or To check is on screen; its `.crumb-gh` link is hidden from 820 px, where the top bar's `.tb-gh` shows.

## Fold state is per viewer

`S.leftFolded` and `S.rightFolded` live in `localStorage` (`review-page:left-folded`, `review-page:right-folded`) through `saveLocal`, read in `boot()`. They never go to the site's docs. `S.rtab` (`diff` | `code` | `repro` | `ask`), `S.codeRef`, `S.composing` and `S.composeView` are per page load and reset on every route change; `S.tab` belongs to the commit view. `S.cfile` (open file per commit), `S.diffOpen` and `S.diffView` last for the page load; a file route seeds `S.cfile` once per hash, so a later pick wins.

## Why the panel renders each part once

`findingQuestions(f)` carries ids `render()` uses to restore the caret (`fq-<id>`); line-number buttons are `ln-<key>-<n>`, so focus survives opening a stretch, and `[data-keep-scroll]` bodies keep their scroll through a render (not on a route change). `sidePanel()` renders only the active tab's body, and `findingView()` places each part exactly once per mode: on `dock` and `inline` the Reproduction row is a plain button to the Repro tab with no body, so `evidence()` (`f-steps`, `f-behavior`) exists once. A duplicate id loses typing on the phone.

## The tile bar

`actionRow(f, st)` hands the reviewer's own unposted findings to `actionBar()`: Dismiss/Restore (grey), Park/Un-park (amber), Ask (violet, `showAsk`), Finalize/Unfinalize (green, `finalizeButton`) and Write/Edit (blue primary, `focusComment(f)`), which becomes a Next finding link once finalized. While the composer is open the bar drops Finalize and the primary, as in the mock. The bar is `position: sticky` as the last item of `.main`, so it never covers the last card. Posted and GitHub-sourced findings get `threadBar()` for an editor: grey Dismiss/Restore (theirs only), green Resolve/Done/Reopen (Resolve when it is still open on GitHub, Done otherwise, Reopen when done; none on a dropped or resolved-here finding, where Restore is the only undo), violet Ask, blue primary acting on the thread card's last open reply (`openReplies(mine).at(-1)`: Reply, Add reply to review, ✓ Reply in review). The card's `replyEditor(a, { bar: true })` hides its own Add button for that reply only; `roundView` keeps it. `setReply(a, decision)` is the one approve write (copies `draft_reply` into `reply_body` when that is null), and the primary flushes the textarea's pending save (`saveDraft` returns the write) before it re-reads the text. Resolve is page-only; its state reads "Resolved here". Read-only viewers keep the text row.

Finalize = lock + add to review: it writes `{finalized: true, finalized_at, decision: 'approved'}` (`finalizing()`, also used by Include and Include all on Your review). Unfinalize writes only `{finalized: false, finalized_at: null}` and keeps the decision: writing `open` would make the next private sync delete a comment already in the GitHub pending review. Unfinalize is the way to edit a finding in the review; Park or Dismiss takes it out, and Your review's Remove and the Dismiss tile both unlock it as well, so nothing out of the review stays locked. Finalize is held on a dropped finding until it is restored. "Post on its own instead" (`decision: 'post_now'`) sits on the green comment card of a finalized finding. `sync.rb` reads the same fields as before.

## The finding page

`findingView()` stacks: crumbs, banners, the header (`findingChips(f)`: label with its kind icon, tag, confidence with a check when verified or reproduced, Finalized; the subject as `h1`; "Edit details" holding the label, tag, confidence and subject controls, or provenance for a posted or GitHub finding), the phone's hunk (`code(true)`), the thread, the comment card, the explanation (`#f-explanation`, left out when the comment already contains it), the rows card, then asks, the inline panel, `fixCard`, and the tile bar. A finding to check adds the proof meta, proof ladder and call card after the thread.

- **Rows.** `findingRows(f, repro, locked, skipped)` is pure (`test/page_finding_test.rb`) and gives the Impact, Reproduction and Root cause one-liners; GitHub findings get none. A row opens in place (`S.rowOpen['<id>:<key>']`), except Reproduction on `dock`/`inline`, which opens the Repro tab.
- **Comment card.** `commentState(f, st)` gives `posted` / `post_now` / `finalized` / `edited` / `draft` (`test/page_comment_test.rb`). Closed it is a button (`#f-compose`) over the rendered text; open (`S.composing === id`) it is the textarea with Cancel / Save, and GitHub preview / Changes vs Claude's draft swap it via `S.composeView`. Cancel is `cancelComment(path, S.composeOpening, S.composeTyped)`: nothing typed writes nothing, so a body changed meanwhile stays; typed text is put back with `saveSoon` then `saveDraft`, so a queued autosave of it is replaced, not raced. `post_now` shows only when finalized: Unfinalize keeps the decision, and the card opens for editing again. `posted` renders no card: the thread already shows the posted comment. Phones compose in place too (shortcut S18).
- **Panel tabs.** Diff, Code, Repro, Ask Claude follow the WAI-ARIA tabs pattern: roving `tabindex`, arrows / Home / End, `.rpbody` is the `tabpanel`, and the fold button sits outside the `tablist`. The panel shows when there is a code excerpt, a question, repro content or a stored ref in the finding's text.
- **Code tab.** `refFor(href)` reads `S.data.refs` (written by `build.rb`, see `code_links.ai.md`), and `codeWindow(text, start, end, around)` gives the rows, 12 lines either side or the whole file. One delegated click handler on `.plain a[href]` opens a stored link with `showCode(href)`; a modifier-key click, the phone layout or an unstored link follows the href. `.plain a[href*="/blob/"]` gets the `<>` chip from CSS.
- **Diff tab.** `fileDiff({ key, commit, path, items, thisId, hot, only, threads })` draws a file at a commit: `diffRows(patch, text, open)` (pure, `test/page_diff_test.rb`) gives `-` rows with the old number, `+` and context rows with the new one, and a `{ skip: { from, to } }` row for each unchanged stretch before, between and after the hunks (after only when the text is known), or that stretch's lines when `open` holds its start. Stretches holding a card or the hot line start open, plus `S.diffOpen[key]`; Whole file (`S.diffView[key]`) opens all. A file with no patch shows Whole file only. `cardsByLine(items, thisId)` (pure, tested) places the cards: this finding takes the GitHub findings on its line as "raised it too" (same commit only, S24), the rest are links (S23), line-less ones go on top. The finding uses `whereNow(f)` for its commit and line; on dock widths `centerThisCard()` scrolls the This finding card a third of the way down once per route, and again on unfolding the panel or coming back to the Diff tab. On phones `rowsAround(rows, from, to, reach)` (pure, tested) keeps four rows either side of the finding, inside its stretch.
- **Generated files** are `generated(path)` (see the left column); the rule is page-side only.

## Subject lines

`subjectLine(f)` is the one-line title every list, header and diff note shows. A GitHub finding's subject is often an HTML comment or markdown, so it reads `plainLine(subject, body)`: the first non-empty line with comments, tags, `*`, backticks, `#`, `>` and emphasis underscores stripped (underscores inside names stay). Claude's subjects show as written. The subject input keeps the raw text.

## Colours

Action colours are token pairs on `:root`, redefined in both dark blocks: `--dismiss-*` grey undoes, `--park-*` amber later, `--ask-*` violet Claude, `--write-*` blue writes, `--final-*` green settles, `--block-*` red stops.

## Long file paths

`.pathcut` wraps a `<bdi>` in an rtl span with an ellipsis, so a path is cut from the start and the file name and line stay visible; the full path is in `title`.

## Tests

Page tests pull functions out by `^function name(`; keep top-level function names at the start of a line.
