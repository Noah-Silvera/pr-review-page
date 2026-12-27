# Changelog

Newest first. A line starting with "Action needed:" is something you have to do after
updating; entries without one need nothing from you.

## 2.2.44

- Adds a LICENSE file: all rights reserved. The skill's `license` field said MIT, which was never granted; it now points to LICENSE. Nothing changes in how the plugin works.

## 2.2.43

- `review-page reproduction put` and `reproduction fix` take their options again: `--file`, `--head`, `--result`, `--name` and `--note` failed with "invalid option" in 2.2.42 because the command was missing from the list of commands that read their own options. Nothing needs doing; the `--` workaround is no longer needed.

## 2.2.42

- `review-page findings export <owner/repo/n> --out <file>` rebuilds the findings file a page was built from out of the page itself: every finding Claude wrote (round findings too, whatever its decision), the ruled-out candidates and the commit verdicts, with lines written so `build` puts each finding back where the page has it. A round or a `publish --replace` no longer needs the session that wrote the original file, so any machine that reaches the page server can rebuild a page. `build` keeps a `fingerprint` the file carries, so a subject the reviewer edited no longer makes the replace refuse.

## 2.2.41

- A question to Claude whose line is no longer in the pull request can be opened from the left column again: it shows its conversation, with Resolve, in the commit's Outdated card. The commit keeps its "to check" until you resolve the question.

## 2.2.40

- In the Files view, every finding, GitHub comment and question to Claude under a line has a header strip: click it to fold the card down to one line (kind, first line, state) and again to open it. "Hide n comments" in the code bar, or `c`, hides them all and leaves a small badge at the end of each line that had any; click a badge to show that line's. Folds last for the browser session, and a card reopens when it gets a new reply.

## 2.2.39

- The left column no longer lists a commit's files. Open a commit to reach its files: the commit page's Files list (with its Find a file box) and the Files view's sidebar are the file navigation now.

## 2.2.38

- The review command and skill now tell Claude to write a finding's explanation, impact, reproduction steps and root cause as markdown (backticks around identifiers, fenced snippets, bullets, bold for the key point, blank lines between paragraphs), and `docs/findings.md` says the page renders them. Findings converted from a code-review report label the failure scenario in bold.

## 2.2.37

- A new `pre-existing` tag marks a finding about a problem already on the base branch that the pull request does not cause. The page shows it like any other tag, `findings edit <key> <id> --tag <tag>` sets a tag after publish, and `fix plan` leaves these findings out. `sync` holds one whose comment does not carry the `(pre-existing)` decoration (`**issue (pre-existing):**`), and outside the diff it keeps that decoration ahead of `Line N:`.
- `sync` no longer plans a comment on a file the pull request does not change, which GitHub refuses; it reports a problem asking you to put the finding in the review summary instead.

## 2.2.36

- A new per-repository `remote` setting names the git remote that points at the repository in your clones, for clones where `origin` is your fork and the repository itself is another remote such as `upstream`. A clone, its `local_dir` and its team file are matched against that remote, and `checkout up` fetches pull request heads from it. It defaults to `origin` and is read from your config file only, never from a team file. Publishing reproductions still pushes to `origin`.

## 2.2.35

- The outcome bar, its legend and the progress dots in the top bar now colour a posted finding green, one waiting in your review light green and a dismissed one blue, so grey only ever means a finding you have not decided yet.

## 2.2.34

- Pins the review page server 0.6.0 release, which adds the dashboard's Keep button (2.2.32). A server installed as a service restarts at the first session after this update and fetches 0.6.0; one started by hand keeps its old version until it restarts.

## 2.2.33

- A finding's Impact, Reproduction steps and Root cause now read as rendered text, once, with their links working. Click the text or Edit to change it; the box grows to fit everything you wrote, and Done or Esc goes back to the text. The page address remembers which one you are editing.

## 2.2.32

- The review server's dashboard has a Keep button on a review that was archived only because you are no longer asked to review it (say a teammate's review cleared a team request). Kept, it stays in Ready to review until the pull request closes; press Kept to let it archive again. It reaches you with the next review server release.

## 2.2.31

- The browser tests no longer reach the internet for the page's fonts, which made a full run fail now and then with a 30 s page load timeout. Nothing changes on the page.

## 2.2.30

- The count under Post review no longer starts with "Posts 0 comments and 0 replies" when only top-level replies or findings posting on their own go out.

## 2.2.29

- A resolved thread that someone replies to again reads "New reply" in amber in the commit overview, not "Resolved on GitHub" or "Resolved here".

## 2.2.28

- Post review works when all you have queued is top-level replies or findings posting on their own: the button no longer waits for a comment, a reply or a summary, the prompt says there is no review to submit, and sync posts those without submitting an empty review (GitHub refuses one).

## 2.2.27

- Top-level comments on the pull request (issue comments and the bodies of submitted reviews, from people, not bots) now show in full in the "Reviews on GitHub" card, each with a Reply that holds a draft like a line-thread reply does: saved as you type, and listed under To check's Drafts until it is posted. GitHub has no pending-review slot for a top-level reply, so "Post on sync" sends it as its own comment on the pull request, only when you give the Post review go: the prompt names how many, and sync shows each as a `post_comment` public action behind the confirm hash.

## 2.2.26

- Pins the review page server 0.5.0 release, which adds the dashboard's Repositories filter (2.2.25). A server installed as a service restarts at the first session after this update and fetches 0.5.0; one started by hand keeps its old version until it restarts.

## 2.2.25

- The review server's dashboard has a Repositories filter beside Search: tick repositories, or a whole organization, to see only their reviews. The choice lives in the address (`?repo=owner/name`, `?repo=owner/*`), so a link keeps it and nothing is stored; it combines with Search, and removable chips show what is applied. It reaches you with the next review server release.

## 2.2.24

- The first session after an update says in one line which version it moved from and the first line of the new version's entry here; a first install and unattended sessions stay silent.
- When the `review-page` CLI you run is not the version of the review-page skill loaded in the session, every command warns on stderr and says to run `/plugin update` and start a new session, or to run the CLI that came with the skill.

## 2.2.23

- `findings edit --walked` takes `--transcript <file>` in place of screenshots, for a walk with no browser in it such as requests to an API: the saved requests and responses (at most 100 KB) become the walk's log on the page, a seen walk still lets the root cause be `proven`, and sync never posts it.
- On a phone, a reproduction's long log or transcript scrolls inside its box instead of widening the finding page past the screen.

## 2.2.22

- The page no longer lists someone else's comment once its thread is resolved on GitHub: not in the commit's lists, the left column, the walk or the diff beside a finding. Its own link still opens it, and a new reply from someone else brings it back.

## 2.2.21

- The page says "found by" under a finding that one review source raised, not only under one that several raised.

## 2.2.20

- `threads` marks a thread on a commit a force-push removed as `moved`, with the commit and line that hold it now, or `outdated` when none does, and `answer` warns about such a thread. The skill says to read the code there.

## 2.2.19

- `fix plan`, `fix record` and `fix walk` given a head the page was not built at now say which head the page has and print the commands that rebuild it at the PR's head. The skill says to rebuild the page every round, also after a rebase-only push with no new findings.

## 2.2.18

- `fix record` takes `--reading looks_not_fixed` for a finding that claims no behaviour, with the reason in the reading file, so one the reader judged unfixed shows on the page as "Looks not fixed" instead of "Checked in the diff". `fix plan` offers both readings for those findings.

## 2.2.17

- `fix plan` leaves out findings raised at the head it plans for, which have no fix to check yet, and says how many it left out (`raised_at_head` in `--json`). `build` and `round record` now stamp each new finding with the head it was raised at; findings on pages built before this are planned as before.

## 2.2.16

- `review-page findings edit <key> <id> --subject <text>` changes a finding's subject.

## 2.2.15

- `review-page findings drop <key> <id>` retires a superseded finding as the page's Dismiss does; it refuses one already posted to GitHub or finalized.

## 2.2.14

- `review-page findings list <key> [--json]` lists the page's findings with their tag, decision and latest fix check.

## 2.2.13

- `review-page findings show <key> <id> [--json]` prints one finding of the page: subject, label, tag, decision, explanation, suggestion, impact, reproduction steps and root cause.

## 2.2.12

- `findings from-code-review` run in a jj workspace without git now finds each finding's commit with `jj file annotate` at the PR head, instead of putting every finding on the newest PR commit that touched its file.

## 2.2.11

- Tests only: a duplicate test helper is gone. Nothing changes for you.

## 2.2.10

- `threads` prints the `sent` threads first, oldest last reviewer message first, and the skill answers them in that order, one finished answer at a time.
- An answer to a plain question that asks for a change now says the change was not made and that the **Change** button beside Ask sends it as a change request.

## 2.2.9

- A round now reads what changed since the last round with `git range-diff` (or the page's "Changes in this range" view) and reviews only the commits it marks changed or new, instead of `git log`, which after a rebase lists every commit again.

## 2.2.8

- Tests only: the build tests' fake GitHub and sample findings moved to a support file, and `scripts/seed-sample-page.rb --site <local url>` publishes a sample page from them to a throwaway local server. It refuses any site that is not local. Nothing changes for you.

## 2.2.7

- `publish --dir` takes the directory `build --out` wrote as well as one holding a `build/`, so the documented "build into `build2/`, then `publish --dir build2/ --replace`" works instead of failing with ENOENT.
- `publish --replace` from another directory copies that build over the state directory's `build/` and writes its `url`, so `review-page status` reports the new head and the next `--previous` reads the new build instead of a stale one.

## 2.2.6

- `findings from-code-review` warns on stderr with how many findings came without a `verdict`. They are still marked `plausible`, but the review now knows to check each against the code instead of leaving the confidence column meaningless.

## 2.2.5

- `build` checks the findings file's top level before it uses it: a file without `pr`, `commits` that are not a list, and a `commits` entry that is not an object or has no `sha` are refused with the file, the field and the entry's index. Until now a missing `pr` failed with `"/" is not owner/repo/number` or no message at all, and a bad entry crashed the build. A file that built before and has none of these problems builds as before.
- The round instructions now say `build` takes the whole findings file the page was built from (with an example of its top level), and to read it before writing it.

## 2.2.4

- `findings from-code-review` takes the report as code review prints it, a bare JSON array, as well as an object with a `findings` array. Until now a bare array crashed it with a TypeError. Any other shape is refused, naming both.

## 2.2.3

- A fresh install whose settings were saved before guided setup ran (a repository's `local_dir`, say) now gets guided setup, not a stop listing every upgrade note since the first version. Without a setup record, setup is due.

## 2.2.2

- A round's error for a verdict that still carries `draft_reply` now says the reviewer writes the reply, rather than naming one person.

## 2.2.1

- Tests only: every after-update step now runs twice over fixture data in the suite, and its second run must change nothing. Nothing changes for you.

## 2.2.0

- After an update, the plugin finishes the job by itself: the session-start hook starts `review-page after-update` in the background, which runs `pages refresh` once per version and each one-time data move once (the first is `repro migrate --all --apply`). A failed step runs again at the next session start and is reported once. `review-page after-update` runs the steps by hand. Nothing runs when the CLI is used from a checkout rather than an installed plugin.

## 2.1.0

- `review-page pages refresh [--dry-run]` puts this version's page code on every page whose code is older, the way `publish --replace --page-only` does for one page. A page keeps the code it was published with, so until now a page-code change reached only new pages.

## 2.0.0

- Action needed: run `review-page repro migrate --all` (a dry run), then again with `--apply`, if any of your pages were built before 1.3.0. From 2.0.0 the page, `findings check`, `findings edit`, the fix plan, `repro run --on fix` and `sync` read the runner's record only from `reproduction/<id>-runner`; a page still holding `repro/<id>` docs stops showing its runner cards and loses that evidence. `sync` writes a published repro to the runner's reproduction doc, never to `repro/<id>`, and `repro upload` no longer deletes old docs. `repro migrate` stays, without its before/after comparison of `findings check` and the fix plan, which 2.0.0 cannot make; it now also refuses a `repro/<id>` record that names another finding.

## 1.13.6

- The Related tab counts its rows as "n official · n interim", the feed's `source` values, instead of naming one team's analysers.

## 1.13.5

- `sync` rebuilds a published repro's link block from its record when the block is in an older format, so a format change reaches every comment that is not posted yet. A block holding a line the reviewer wrote, and the comment of a posted finding, are left alone.

## 1.13.4

- `repro new` refuses a finding id the published page does not have, instead of leaving a repro that `repro upload` later refuses. Before the page is published it takes any id, and when the page cannot be reached it saves the repro and warns.

## 1.13.3

- `repro upload` re-runs a force-pushed repro even when the page no longer lists its old commit among the rewritten commits: it reads the old commit's title from the local repository and needs exactly one PR commit with that title. It used to refuse.

## 1.13.2

- The review-page skill shows how to reproduce a coverage-gap finding: run the PR's own spec with `--without` and the code removed, instead of a new test that passes and reads `not_reproduced`.

## 1.13.1

- `repro run --on fix` exits 3 when the run at the head did not run, as documented, and prints the runner's reason under the `cant_tell` line; it used to exit 0.

## 1.13.0

- A `repro run` that could not run (exit 3) no longer replaces a `reproduced` or `not_reproduced` record or its runs. The record keeps its verdict and notes the attempt in `failed_attempt`; the attempt's runner output goes to the repro's `failed-runs` directory, and the command says which record it kept.

## 1.12.0

- `round specs` says why a side errored: a `since: <reason>; head: <reason>` line under the row, and `old_reason` / `new_reason` in `--json` and the round's `results.json`, only for a side that errored.

## 1.11.0

- `round record ... --specs ran --replace` redoes a round that was recorded `static` or `unchecked`: it replaces the round's verdicts, its round doc and its `rounds.json` entry, and keeps the findings it recorded. It refuses a round that already ran, and any `--specs` other than `ran`.

## 1.10.0

- A round recorded `--specs ran` stores how many specs ran (`spec_count`). When none applied to the new code, the page says "no spec applied" and "Specs were ready, but no spec covers the new code, so none ran this round." instead of "Static round". Record such a round as `ran`, not `static`.

## 1.9.0

- `round status --static` reports `specs: static` with the reason "the round was started without a stack", for a round its starter knows cannot run specs. `/pr-review-page:round` passes it when its prompt says the round is static.

## 1.8.0

- `round status` counts only author replies on threads the reviewer started. Replies on bot threads or other people's reviews and top-level comments no longer make a round due, and with no new commits, no reviewer threads and no page findings it says "no page threads or findings". `author_activity` stays; the new `activity_on_reviewer_threads` holds what counted. The reviewer is the login from the page's last sync.
- `round findings <ref> [--json]` lists the page's findings, pending ones included, without a sync or a GitHub call.

## 1.7.1

- `checkout up` and `checkout finish` show what the checkout command writes to stderr as it writes it, so a command waiting in a queue says so instead of sitting silent until it ends or times out.

## 1.7.0

- `checkout up <ref> --files-only` runs a new optional per-repository command, `review.files_checkout_command`, for work that only reads files: `/review` uses it before relations. Without the key it is a normal checkout. A plain `checkout up` afterwards runs `review.checkout_command`, and `repro run` and `round specs` refuse a files-only checkout until it has.

## 1.6.0

- `repro run` and `round specs` run only in the review's own checkout (`checkout up`). Without one, or when its folder is gone, they refuse before the attempt and record nothing; they no longer fall back to the clone around the working directory.
- A command runner that exits 3 is quoted: the reason reads "runner could not run: " and the last line it printed.

## 1.5.2

- `threads` says on stderr when the review's checkout is at another head than the page, so answers are not written against code the page does not show.

## 1.5.1

- Answers and round findings get their code links even when the review's checkout folder is gone or is a stale jj workspace: the linker falls back to the repository's `local_dir`.

## 1.5.0

- `checkout up` stops a checkout or finish command that runs past `review.checkout_timeout` (default 1800 seconds), with its whole process group, and says so, instead of waiting in silence. When the recorded checkout folder is gone it says so before checking out again.

## 1.4.3

- Guided setup asks for your own relations feed command (`docs/relations.md`) instead of walking through one team's.

## 1.4.2

- Developer notes no longer name a particular team's relations feed; the feed is whatever `relations.cmd` points at.

## 1.4.1

- `docs/relations.md` is the contract for a relations feed command, and `examples/relations-from-file` with `examples/relations.json` is a worked one. `config show --repo` names `--changed` in `relations.cmd`'s call, as the command has always passed it.

## 1.4.0

- `review-page repro migrate --key <owner/repo/n> | --all [--apply]` moves a page's runner records from `repro/<id>` to `reproduction/<id>-runner`, with the fix results this machine holds. It is a dry run without `--apply`, re-renders the page before it writes, refuses a page where `findings check` or the fix plan would change, and changes nothing when run again.

## 1.3.0

- `repro upload` writes the runner's result as a general reproduction named `runner` (`reproduction/<id>-runner`) and deletes the finding's old `repro/<id>` doc. Its fix re-runs are the `fix` map, and sync writes a published branch back into it. The page, `findings check`, `findings edit --root-cause-basis proven` and the fix plan read both kinds, the new one first, so pages from before this keep working.

## 1.2.1

- The reproduction format takes an optional `runner` object, and the plugin can turn a runner record into a general reproduction, with its fix re-runs as the `fix` map and its published branches as links. Nothing writes one yet: this is the first step of moving the runner onto the general format.

## 1.2.0

- The built-in reproduction runner no longer assumes RSpec. A reproduction is a file plus a command, judged from a JUnit report, the exit status or, for RSpec projects, RSpec's JSON report; the skill and the page speak of reproductions, not specs (1.1.3 to 1.1.6). The runner keeps its own record beside the general reproductions, as `docs/reproductions.md` now says.

## 1.1.6

- The page, `findings check` and sync say "reproduction" where they said "spec": the Incomplete reason, the proof ladder's first rung, the repro summaries and asks. A reproduction quoted in a comment is fenced with its file's extension instead of always `ruby`.

## 1.1.5

- The skill's "Set up reproductions" and "Reproduce findings" no longer assume RSpec: they speak of a test or script in the repository's own style, and the RSpec advice (spec levels, the `rspec` classifier) sits under short "RSpec projects" notes.

## 1.1.4

- A reproduction is a file plus a command: `repro new --path <repository path> --file <file>` (the old `--spec-path` and `--spec-file` still work), and `--command '["sh", "{path}"]'` gives one reproduction its own command in place of the repository's test command, for a script or a `curl` call. Publishing a branch still commits the file.

## 1.1.3

- The built-in runner can judge a run from the JUnit XML report most test frameworks write: set `repro.classifier` to `junit` and put `{report}` in the test command. A failure fails the reproduction, an error is a crash, and per-test results let a fix count as partly fixed. The `rspec` reader stays, for RSpec projects only.

## 1.1.2

- The review command makes reproductions only where the repository turned the rule on, and then the way your own review skill or agent rules say, recording them with `reproduction put`. It uses the built-in spec runner only when those rules name no other way and the runner is set up. The skill documents the format and the rule.

## 1.1.1

- Guided setup asks, for each repository you review, whether its reviews should require reproductions, and the upgrade check asks once if you set up before. Turning them on prints an instruction to paste into your review skill so your reviews make them.

## 1.1.0

- Action needed: turn reproductions on to keep the reproduction rule. It is now off unless a repository asks for it: `review-page config set --repo <owner/repo> reproductions yes`. With it off, findings check, the page and sync no longer ask for reproduction steps or a reproduction before a finding that claims behaviour posts. Pages built before this keep the rule.

## 1.0.6

- `findings edit --walked` now records the walk as one of the finding's reproductions, named `walk`, so it shows with the others and counts like them. Walks recorded before stay on the page as they were; walking again replaces them.
- A finding's Reproduction row on the page now says what its reproductions found, and a proven root cause backed by one is no longer marked as having no evidence.

## 1.0.5

- `review-page reproduction put` adds or replaces a reproduction on a published page, and `review-page reproduction fix` records whether it passes at a newer head. `fix plan` asks for that result and `fix record` uses it like a re-run spec repro. A round's new findings publish their reproductions too.
- `review-page review show <key> --json` prints the PR's head, base and commits, the findings with their reproductions, and the review's checkout, for whatever produces your reproductions.

## 1.0.4

- A reproduction that ran, whatever its verdict, now counts as evidence for a finding that claims behaviour: `findings check` no longer lists it as incomplete, the page no longer marks it Incomplete, and `sync --apply public` posts it without `--allow-unproven`. A reproduced one also lets `findings edit --root-cause-basis proven` through.

## 1.0.3

- A finding in `findings.json` can carry `reproductions`: anything your agents ran to show it is real, such as a test, a script or a walk through a review app, with its verdict, command, files, runs, screenshots and links. The review page shows each one under the finding's Repro tab. The format is in `docs/reproductions.md`. `root_cause_basis: proven` is accepted in a findings file when one of them is reproduced.

## 1.0.2

- The review command and skill no longer tell Claude how to treat layered PRs, to hardcode values in reproduction steps, or to do setup through the review app's admin. Those were one reviewer's habits; put them in your own review skill if you want them.

## 1.0.1

- On a Mac, the review page downloads a ready-built server (Intel or Apple silicon) the first time it needs one, as it already did on Linux. You no longer need Rust or a `server_bin` setting there.

## 1.0.0

- The plugin is now `pr-review-page`, installed from its own marketplace: `claude plugin marketplace add https://github.com/Noah-Silvera/pr-review-page`, then `claude plugin install pr-review-page@pr-review-page`. Its commands are `/pr-review-page:review` and `/pr-review-page:round`.
- Action needed: uninstall `framework-review-page` once this one is installed, so the two don't both run at the start of a session.
- Your config, review state and cache move from the `framework-review-page` folders to `pr-review-page` ones the first time any `review-page` command runs, the session-start hook included (`~/.config`, `~/.local/state` and `~/.cache`, or your `XDG_*_HOME`). Your port moves with them. Where both folders exist, files from the old one move in unless a file of the same name is already there; those stay put, and `review-page` names them on stderr.
- An installed server service moves too: at the start of the next session, or on `review-page serve install`, the `framework-review-page` units (or the `com.framework.review-page` launch agent on macOS) are stopped and removed and `pr-review-page` ones take over the same port.
- Action needed: a `dispatch.review_command` or `dispatch.round_command` you set yourself that names `/framework-review-page:review` or `:round` needs the new names.

## 0.74.1

- A finding on a file the PR doesn't change now shows that file in its Diff tab, with the finding's line marked and the note "This PR doesn’t change this file", when the finding links to the file. It used to say the file's text was not in the review data.

## 0.74.0

- A copied link now opens the review page as you see it, not just the page you are on. On a finding: the side panel tab, the code it shows (and Whole file), the open Ask Claude conversation, and whether you are writing, previewing or have closed your comment. A question in the left column opens straight on its conversation.
- On a commit: the open file, Whole commit or Push n, and the panel's File / Related with List / Graph and This PR / All.
- On any diff: the lines you selected (the link opens the fold around them and puts the cursor on the first), Changes or Whole file, and in the Files view Side by side or Unified. A link with a layout wins over the reader's own saved choice without changing it.
- Folds and filters: Ruled out by Claude, Edit details, Reproduction, Asked before, the "why" notes on related files, warnings, a finding's rows and walk screenshots, a closed commit message, "Hide what came in from main", and the file filter for the commit on screen. Folds now belong to the page they are on, so leaving the page closes them.
- Every one of these changes the address in place, so none of them adds a Back step. Still yours alone: folded diff lines, column widths and folds, scroll position, the "n done" folds, the left drawer and Wrap long lines.
- An Ask Claude link from a computer opens the Ask Claude screen on a phone, and a phone's Ask Claude link opens the side panel tab on a wider screen.

## 0.73.0

- On a tablet (744 px and wider) the Files view opens too. The file list and related files sit in a drawer you open with "Files · Related" in the top bar; picking a file shuts it. Whether the drawer is open is part of the page address.
- Picking a related file on a tablet shows the relation side by side, with a bar above it: the relation, "Relation n of m", ↑ and ↓ to move between relations, and × to close it.
- The tablet commit page follows desktop: "Open graph" replaces the graph, and the Related tab is a list.

## 0.72.0

- Picking a related file in the Files view shows the relation: the line that links the two files on the left and the line it points to on the right, both scrolled to that line, with an arrow between them. List and Graph, This PR and All, and the picked relation are all part of the page address, so a copied link opens the same state.
- A related file outside the PR opens in the Files view, where you can read it and step back to the relation with the back arrow. Esc leaves the Files view in one step from anywhere in it.
- The graph moved from the desktop commit page to the Files view. The commit page keeps an "Open graph" link that opens the Files view on the graph.
- On a phone, tapping a related file opens a relation page with ↑ and ↓ to move between the related files. Tablets are unchanged.
- Opening a big file no longer freezes the page while its colours are worked out; they fill in a slice at a time.

## 0.71.0

- Side by side with Wrap long lines off no longer pushes the right half off screen when a file has one very long line. A line longer than 120 columns and longer than 99% of the file's lines now wraps inside its half; each half is as wide as the longest of the other lines, which still scroll sideways as one piece.
- The Files view's diff is no longer wider than its longest line needs; its width was measured in the page's text font rather than the code font.

## 0.70.0

- The Files view draws the first screen of a long file at once and the rest while the page is idle, already coloured, so a 3,000-line file shows coloured code in about a tenth of a second. Search in the page and long selections see only what is drawn until the fill finishes, under a second on such a file.
- Clicking a line in the Files view redraws only the part of the file that changed, in a third of the time or less on a long file, and side by side no longer jumps when you click.
- Once the open file is drawn, the commit's other files are drawn in the background, so the next file opens without a wait. Their colours appear when they come on screen.

## 0.69.0

- The Files view draws a long file much faster. A 3,000-line file now takes about a fifth of its old time side by side and under a third unified. The diff is drawn in blocks the browser skips while they are off screen, so a very fast scroll can briefly show an empty stretch before it fills in.
- Clicking a line no longer re-colours the whole diff: rows keep their colours from one draw to the next.

## 0.68.0

- The Files view shows a changed file side by side, removed lines on the left and added lines on the right, with a Unified | Side by side switch above the diff. Side by side is the default and your choice is remembered. It only applies when the diff area is at least 900 px wide; narrower, the file shows unified and your choice is kept for when the window widens. New and deleted files always show unified. Wrap long lines wraps inside each half; with it off, the diff scrolls sideways as one piece.
- The Files view remembers its sidebar tab (Files or Related) between visits.

## 0.67.0

- Code is coloured in diffs and file views, with the GitHub light and dark themes, for Ruby, ERB, HTML, JavaScript, JSON, YAML, CSS, SCSS, Markdown, shell and SQL. Rows are drawn plain first and take their colours right after the first draw, starting with the lines on screen. A file whose text the page does not have stays plain.
- Pins the review page server 0.4.0 release. It serves the highlighter gzipped from one address shared by every review page and tells the browser to keep it, so the browser downloads it once rather than once per page and visit. A running server keeps its old version until it restarts; until then the code is still coloured, but the highlighter is sent uncompressed on every visit.

## 0.66.0

- A commit's file can open across the whole page: the expand icon beside the side panel's fold button, or `f`, opens the Files view, with the diff at full width and a sidebar holding the commit's files (with their Viewed eyes) and the Related tab. Picking a file in the sidebar switches to it in place. The back arrow, `Esc` or the browser's Back returns to the commit page where you left it. Below 1024 px wide the link opens the usual file page.
- In the Files view the Changes / Whole file, File at commit and Wrap bar stays at the top while the diff scrolls, with Previous change and Next change buttons that jump between runs of added and removed lines.

## 0.65.0

- The Related tab ends with a "May be missing from this tab" list: the kinds of relation the feed is known to miss for that file type, each with a link to the upstream issue or pull request that would fix it and its state. Needs framework-marketplace 0.13.0; with an older feed the list is not shown.

## 0.64.0

- Action needed: update the framework-marketplace plugin to 0.10.0 or later as well. The review page now passes the pull request's changed files to the relations feed, and an older feed refuses the new option.
- The Related tab shows Ruby LSP's answers as verified rows. Before, they showed as possible guesses.
- Relations now cover method calls and constants in the pull request's files, answered by Ruby LSP. A call it cannot pin to one method on a known receiver shows as possible; a call with more than five candidates shows nothing.

## 0.63.0

- The Related tab says, for each section, how many rows came from Ruby LSP and how many from our rules, for example "12 from Ruby LSP · 30 from our rules"; nothing is shown when no row has a source.
- Relations now boot the app once per review, with no services started, and ask Ruby LSP for routes, callbacks and associations. A first run installs four pinned gems into the checkout's `tmp/framework-relations/` and can take several minutes, so `relations.timeout` now defaults to 900 seconds (it was 120).
- When `relations.cmd` is set, a failed feed now stops the review at that point and shows the feed's reason; before, the review went on with name matching. Unset, nothing changes.
- Update the framework-marketplace plugin to 0.7.0 as well.

## 0.62.0

- Relations are now an optional step of the guided setup, asked per repository after `review.checkout`, with the cost and the limits spelled out: a one-time `framework-relations setup` (it installs the rubydex gem and the JavaScript parser into a cache directory), then a first run of about a minute and up to about 1.5 GB of memory on a large pull request per review, instant from the cache until the head changes. Unset, there is no Related tab and nothing else changes.
- Optional: to turn relations on, run the framework-marketplace plugin's `relations/exe/framework-relations setup` and then the `review-page config set --repo <owner/name> relations.cmd <launcher>` line it prints. Update the framework-marketplace plugin to 0.6.0 first.

## 0.61.0

- `review-page relations` no longer runs the code analysers itself: one setting, `relations.cmd`, names a relations feed command, and the review page runs it and reads what it writes. The feed writes each relation in the Language Server Protocol's location shape (`file://` URIs and zero-based ranges), so other language servers' answers can feed the page later. The page shows the same Related rows as before. The command's own identity is part of the cache key, so a changed analyser reruns relations by itself.
- Removed settings: `relations.exe`, `relations.ruby`, `relations.gem_path`, `relations.plugin_paths`, `relations.plugins`, `relations.rules`, `relations.js_exe`, `relations.node` and `relations.gems_cmd`. The command's own flags take over what they did. `relations.timeout` and `relations.gems_private` stay.
- Action needed: run `/plugin update`, then `review-page config set --repo relations.cmd <the framework-relations command from the framework-marketplace plugin>`, then run `review-page relations <pr>` again (each cached relations file reruns once).

## 0.60.0

- Pins the review page server 0.3.1 release. Processes the server starts no longer inherit its listening socket, so one that outlives the server cannot keep the port taken and stop it from restarting. A running server keeps its old version until it restarts.

## 0.59.0

- On Linux, a server restart whose socket cannot listen on its port again ("Address already in use") no longer leaves the server down: it logs which process holds the port to the journal (`journalctl -t framework-review-page`) and starts the socket and service again, once a second for up to 20 seconds.

## 0.58.0

- A round whose `round specs` could not check a spec is now recorded as `--specs unchecked`, and the page says "specs not checked" instead of "specs ran". `round record --specs ran` refuses when that round's spec results hold an error.

## 0.57.0

- The Related tab now lists calls from a PR file into gem code as possible rows, at the bottom of their kind group and only under All. A row shows the gem and its version, and opens the gem's file at the version Gemfile.lock pins, read only. Licensed gems (`relations.gems_private`, default sidekiq-pro and sidekiq-ent) show their rows but never put their source on the page.
- Action needed: run `/plugin update`, then run `review-page relations <pr>` again (each cached relations file reruns once).

## 0.56.0

- `review-page relations` can give the Ruby analyser the source of the project's locked gems as context, so it guesses wrongly less often. No relation ever points into a gem. If the gem step fails, relations still runs without gem code and the Related header shows "Gem code: not used"; tapping it shows why.
- Action needed: run `/plugin update`. To turn it on, `review-page config set --repo relations.gems_cmd <command that writes the gem directories>` (it is run as `<command> <checkout> --paths-out <file>`), then run `review-page relations <pr>`.

## 0.55.0

- Warnings about findings no longer stack as one banner each on every page. The PR overview shows one collapsed row per reason ("9 findings steps do not link the review app"); open it for the finding links and one "Ask for steps on all 9" button. A finding page shows only its own problem, and at most two other notices show above a page, the rest folding into "N more notices".
- Action needed: run `/plugin update`, then rebuild or re-render a review page for the new layout.

## 0.54.0

- `review-page relations` now notices when the analyser itself changes (its code, its plugins, js-xref, or the gem versions on `relations.gem_path`) and runs again instead of reusing the cached relations. You no longer need `--force` after updating the analyser. Each open review's relations run once more the first time after this update.

## 0.53.0

- The Related fold can list JavaScript imports and calls worked out from the code, from the js-xref analyser, and a class's parent shows as "Extends / Extended by". A call matched only by its name shows as a possible row. An import of an npm package shows only when the PR changes that package's line in `package.json`.
- When js-xref fails, the fold says "JavaScript links: text search only", and tapping it shows why; everything else is unchanged.
- Action needed: to turn it on, `review-page config set --repo relations.js_exe <path to js-xref/bin/js-xref.mjs>` (and `relations.node` if `node` is not on your PATH), then run `review-page relations <pr>` and re-render the page.

## 0.52.0

- Method links the analyser guessed from the receiver's name, or from the only class defining that method, now show as verified rows instead of possible ones: both rules were measured right at least 95% of the time.
- Action needed: update the analyser, then run `review-page relations <pr> --force` and re-render the page, for these rows to move.

## 0.51.0

- A Related row for a file outside the PR opens that whole file at the PR head, with the related line shaded, a way back to Related and the amber note for possible links. Graph boxes open it too.
- Action needed: run `review-page relations <pr>` again (it re-runs by itself on an older cache), then rebuild or re-render the page, for these rows to open.

## 0.50.0

- A commit message shows each paragraph as one flowing block instead of lines broken twice.
- A graph box cuts a long folder to its first and last parts (`app/…/order_component/`), so boxes stay narrow
  and more of them fit side by side. Hover a box for the full path.

## 0.49.0

- The Related tab has a Graph view beside the List: the files that point at this one above it, the files it
  points at below, with what relates them written in each box. Possible links are dashed, and so are the boxes of
  files outside the PR. Tap a box to open that file. It shows at most 40 files; the list has them all. The view
  you pick is remembered.
- A commit page opens with the commit message shown.

## 0.48.0

- Related is now a tab beside File in the file panel, and on a phone under the file name. The tab you used last
  opens next time. It counts the related files in this PR that the analyser verified, plus a dashed "+n" for
  possible ones. The list is grouped by kind, This PR by default with All one tap away.
- Possible relations show under each group's "Possible · n · not verified" line, tagged guess (same method name,
  receiver type unknown), text search (a name match the analyser has no link for) or runtime (a name built at
  runtime); tap the tag for the reason. Opening a related file gives a back chip to the list, and a possible
  row's file says why the link is only possible.
- A page with no analyser output for its head has no Related tab; regex matches no longer show on their own.
  Action needed: run `review-page relations <key> --force` once on reviews analysed before this version.

## 0.47.0

- Every file on a commit page lists the PR's files it relates to, in a "Related" fold above the code: the
  constants and methods it uses, the views a controller renders, partials, component templates, Stimulus
  controllers, routes, translation keys, specs and factories, in both directions. A row opens the other file at
  the line. Method matches are marked with a "?", because they match by name only. Pages get it on their next
  build or `publish --replace --page-only`.
- `review-page relations <key>` runs the rubydex-xref analyser on the review's checkout, and the Related fold then
  lists files anywhere in the repository that relate to the PR's files, worked out from the code rather than by
  name. `/framework-review-page:review` runs it after `checkout up` when it is set up. Without it, or when it failed
  or is for an older head, the fold falls back to name matching among the PR's files and says why.
- Action needed: to use the analyser, set `relations.exe` and its other `relations.*` keys for the repository
  (`review-page config show --repo owner/name` lists them).

## 0.46.0

- A comment from someone else (a coworker or a bot) stays in To check until you have replied after their latest
  message, whether you posted the reply from the page or directly on GitHub; after that it waits. A draft reply you
  have not posted does not count. Your own comments also count a reply you posted on GitHub.
- A To check row with an unposted draft reply says "Draft reply waiting for your review" and links to the finding.
- The left column's commit rows show "n to check" and "n drafts not posted", and a row with either is never marked
  done, even when every file is read.
- A comment on a commit the page does not have is listed under "Not on a commit" with a "needs rebuild" pill, and
  To check says the page is behind the pull request head, instead of calling it outdated.
- A reply you are writing has the same "GitHub preview" toggle as a comment, showing how it will read on GitHub.
- A reply can be finalized like a comment: Finalize locks it and adds it to your review, Unfinalize opens it for
  editing again, and Drop unlocks it. Adding a reply to your review does not finalize it, and one that leaves the
  review is unlocked.
- In Your review, a reply you wrote on the page links to its comment as "Reply to @author" instead of a broken
  "Round undefined" link, and a reply's label no longer points at a hidden text box while it shows its preview.
- The left column's commit chips judge a commit by its changed lines, not its sha: a commit split out of a commit you
  already read, or reordered, shows no "new commit" chip. A commit with lines you have not seen says "n new lines", a
  changed one says "n files changed · +a −d", and a reworded one says "message changed" (when both messages are known).
- Finalizing a reply settles the comment it answers, like posting it: the comment leaves To check until they write again.
  A reply you only added to your review does not, and a finalized reply or comment no longer counts as a draft not
  posted.
- A comment waiting on them after your reply no longer keeps its commit's badge open: with nothing left for you to do,
  the commit shows as done (or unread, if files are left).

## 0.43.0

- The commit status moved from the PR page into the left column. Each commit row shows a green check when its
  findings are handled and every file is read, a green ring with an eye when files are still unread, a green ring
  with a check when everything is read but a question of yours is still to send, waiting or answered, a blue number
  on the next commit to read and an outlined number otherwise. Under the title sit the push chip, "n files changed
  since you read it", the finding marks and the Read pill. The bare count and the open questions line are gone.
- The PR page no longer lists the commits. Below 1310 px, where the left column is a drawer, a Commits bar shows
  "n of N done" with one dot per commit and opens the drawer; on a phone it is the way into the commits.

## 0.42.0

- A finding you dismissed stays dismissed: when a rebuild or a round raises the same issue again (same file, same
  title apart from case and punctuation), it is not added back to the page. Restore on the dismissed finding
  still works, and a finding dropped because its comment was deleted on GitHub is not treated as dismissed.
- Replacing a page refuses when a rebuilt finding reuses the id of a different finding already on the page (a fresh
  review run numbers findings from f1 again), instead of skipping it silently. It names both findings and changes
  nothing. Pages published before this version are not checked.

## 0.41.0

- Folding the commits and findings column on a wide screen hands its freed space to the middle column and the
  side panel in proportion to the widths they have now, instead of giving all of it to the middle column.
  Opening the column again puts the side panel back to the width it had.

## 0.40.1

- A commit with no findings to decide, or only ones Claude ruled out, shows the check on the review page
  instead of its number, and "Start here" no longer lands on it.

## 0.40.0

- A commit's Files list puts files that are not counted (VCR cassettes, lockfiles, schema dumps, minified files)
  at the bottom, in their original order. Next and Previous file follow that order too.
- The selected file row is shaded all the way across, eye button included, and the keyboard focus ring stays
  inside the row instead of spilling over the eye button.

## 0.39.0

- A finding to check now reads: title, its explanation in its own box with the Impact field under it, your
  comment box already open, then the verdict, the proof and your call. The Reproduction and Root cause rows
  follow. The comment box does not take focus or scroll when the page loads, and opening a finding writes
  nothing.
- The pills (kind, tag, confidence, and the Steps / Incomplete / Needs your comment warnings) and the "found at"
  line moved into Edit details, so those warnings are hidden until you open it.
- The comment box is smaller: six lines, GitHub preview, Cancel and Save on one line. The "Saving keeps it as a
  draft" line and the "Changes vs Claude's draft" view are gone.
- The "Checked strongest first…" line under Proof is gone.

## 0.38.0

- You can comment on and ask Claude about a removed (red) line: its old line number is a button. The comment or question
  stays on that line, and a comment you add to your review posts to GitHub on the left side of the diff.
- A removed line the pull request as a whole does not remove (a later commit puts it back or changes it) cannot take a
  GitHub comment. Sync says so and leaves it out instead of posting it somewhere else.
- A GitHub comment someone else left on a removed line is still shown as if it were on the new-file line of the same number.

## 0.37.0

- A review you are no longer asked to do goes to the dashboard's Archived section: the PR no longer lists you
  as a reviewer, it is not your own, and you have not submitted a review or left pending comments on it.
- A PR that merged or closed now archives as soon as the watch sees it, not only after a sync refreshed the
  page's saved state, so merged PRs stop showing as open.
- Action needed: rebuild the server (`cargo build --release` in `servers/review-page`) and restart it.

## 0.36.1

- A thread on GitHub no longer shows one reply box per round. A round that wrote no reply, dropped or not,
  disappears once a later round exists, so you see a single box. A reply you typed stays until a later
  round has one too.

## 0.36.0

- Agreeing with a "fixed" or "looks fixed" check now also dismisses the finding, and the button says so
  ("Agree: Looks fixed · not proven. Dismissed finding."). Other verdicts only record your call.

## 0.35.2

- On the review overview, the row with your questions for Claude and its Copy prompt button now comes before
  To check, right under the commits.

## 0.35.1

- A finding in the left list now shows a speech-bubble icon while a question you asked Claude about it is
  waiting: not sent yet, or sent and not answered. The icon goes away once Claude answers.

## 0.35.0

- Every message to Claude is now an Ask or a Change. Ask and Change buttons replace the round send arrow
  under the finding's Ask Claude box, the line-thread reply box and the selected-lines box. Ask works as
  before; Change asks Claude to make the change instead of only answering. A reply in an answered thread can
  go either way.
- A message sent as Change shows a "Change" tag, and its thread says "Waiting for Claude to make the change".
- The copied prompt has two sections when any held question is a Change: "Answer these (do not change code)"
  and "Make these changes". With no Change in it, the prompt reads as before.
- A Change run makes the change the way the Claude session normally develops PRs. The prompt does not say
  whether to commit or push, so a session that pushes by default will push the change.

## 0.34.0

- On wide screens you can drag the edge of the left column and of the side panel to resize them; double-click
  the edge to reset. Widths are kept per browser.
- The eye on each file of a commit marks it viewed, and replaces the Viewed box in the side panel. A viewed file
  keeps its diff on screen.
- The side panel has a Wrap long lines box, and a commit's file list has a Find a file filter when it has more
  than five files.
- A question in the left column opens its answer: a question on a finding opens the Ask Claude tab, and a
  question on a line opens its file and scrolls to it. Pages built before this keep the old behaviour until
  they are rebuilt.

## 0.33.0

- File paths on a review page show the file name first with the folder below it, and a long folder is cut in the
  middle so its first and last parts stay. This holds everywhere a file is named, on a phone and on a wide screen.
  Pages built before this keep the old paths until they are rebuilt.

## 0.32.0

- Code on a review page keeps its size on an iPhone. Safari enlarged the text in code wider than the screen; the
  page now turns that off. Pages built before this keep the old behaviour until they are rebuilt.

## 0.31.0

- Review pages lay out at the phone's own width again. The page had no doctype or viewport tag, so phones drew
  it in quirks mode at desktop width, scaled down. Pages built before this keep the old layout until they are
  rebuilt.
- Dashboard rows on a phone show up to three lines of the PR title, and a row's chip moves under the details,
  so it no longer squeezes the title. The server needs a rebuild or a new release for this to show.
- `publish --replace --page-only` no longer crashes on a page whose text has non-ASCII characters, such as curly
  quotes.
- A plugin update no longer leaves the review page server stopped. The server's own sync job used to restart
  the service from inside it, and stopping the service killed that job before it could start it again. Jobs the
  server runs now leave the service alone, and the restart is one systemd job that finishes even if its caller
  dies.

## 0.30.0

- Pins the review page server 0.3.0 release. The dashboard archives merged and closed reviews even with parked
  findings, and Ready rows show how many commits you've read. A running server keeps its old version until it
  restarts.
- Action needed on a Mac: 0.3.0 has Linux builds only, so a fresh fetch there refuses. Build the server with
  `cargo build --release` in `servers/review-page` and set `server_bin` to it, as the error message says.

## 0.29.0

- A GitHub comment or finding on a file its commit didn't change (an outdated comment whose commit was rewritten
  into one that only touched other files) shows that file's text again. The build fetches the text at the
  comment's commit and keeps it across rebuilds.
- On a finding page, clicking a file in the left column's Files list opens it in the Code tab beside the finding
  instead of leaving for the commit page.
- A commit with more than 5 files has a "Find a file" box above its Files list that filters by a fuzzy match on the
  path: "ordsh" finds `app/views/orders/show.html.erb`.

## 0.28.0

- Desktop commit pages show Next commit once, in the bottom bar; the row above it keeps only the link back to the
  previous commit. Phones keep both.
- A generated file on the commit page shows a dashed, empty eye and says why it isn't counted: "VCR cassette",
  "Lockfile", "Schema dump" or "Minified", then "· not counted".
- "Changed since you viewed" also shows on the phone file page and in the side panel's Viewed box, and ticking Viewed
  clears it.
- When the PR head moved since the page was built, the banner offers two copy-prompt buttons: "Rebuild" (rebuild the
  page at the new head, nothing reviewed) and "Rebuild and review the diff" (a round on what was pushed).
- Merged and closed reviews always go to the dashboard's Archived section, even with parked findings; the row keeps its
  "N parked" chip. This rides the untagged server 0.3.0.
- The reply box under a round verdict says "Write the reply from the verdict and evidence", without "above".
- Browser and node tests for the read mark, the approve warning and the tags after a push.

## 0.27.0

- package-lock.json counts as generated, like Gemfile.lock and yarn.lock: it shows "(generated)" with no eye and never
  keeps a commit unread. The dashboard's chip counts it the same way once the next server build is out.

## 0.26.0

- The dashboard's Ready to review rows end in a teal eye chip with the commits you've read, "3/5", counting only
  commits with files that aren't generated, the same rule as the PR page. It's outlined while partly read, solid once
  all are, and grey at none. It comes with the next review page server build, which isn't released yet.

## 0.25.0

- Picking Approve on Your review warns when commits still have counted files you haven't viewed: "You haven't read 2
  of 5 commits", the first 3 listed with the files left, and Open commit to the first. The Post button turns amber and
  reads "Approve anyway". The copied prompt is unchanged. Below 1024 px the warning is just the heading and the link.
  Comment and Block never warn.

## 0.24.0

- After a push rewrites a commit, its row on the PR page says "1 file changed since you read it" when a file you had
  viewed lost its mark because its diff changed. On the commit page that file carries an amber "Changed since you
  viewed" tag ("Changed" on a phone) until you tick Viewed again. It needs a sync after the push, which records it.

## 0.23.0

- On a commit page, the Files heading has a button that marks the rest of the commit's files viewed in one tap ("Mark
  the other 3 viewed", or "Mark all 7 viewed" when none are). Generated files stay out of it, as they stay out of the count.
- The commit page ends in a tile bar like a finding's. Its teal Mark read tile marks every counted file viewed; once
  they are, it reads Read, and tapping it marks them unviewed again. Beside it is Next commit (Your review on the last
  commit), or Read the diff on a phone.

## 0.22.0

- Ask Claude offers up to three starter questions the review wrote for each finding. Tapping one fills the box and
  sends nothing, so you can edit it first.
- On a phone, Ask and "Asked Claude" open Ask Claude as its own screen, with back to the finding. A link to that screen
  opened on a wider screen shows the finding with the Ask Claude tab.
- The phone's top bar ends in a Your review icon with how many of your findings you have decided ("3/8"). The bar of a
  GitHub comment shows only its GitHub link, without arrows.
- The commit page's bar has no Previous / Next commit arrows from tablet width up; the left column lists the commits.
  Phones keep the arrows.
- The phone file page has a "Wrap long lines" checkbox that wraps the diff's code instead of scrolling it sideways.
- Comparing two versions of a rewritten commit (a Push tab or Changes in this range) shows each differing line in its
  place, with line numbers and three lines around it, the rest folded behind "lines a–b unchanged", and a Whole file
  switch. Lines from the old version sit under "Only in the old version", read from that version's file.
- A candidate Claude ruled out that you restore can post to GitHub: its line is read from the pull request's head
  instead of being left out as unplaceable. Pages published before get the line on their next rebuild.

## 0.21.0

- Each commit row on the pull request page shows how many of its files you marked Viewed ("1/4"), and a teal "Read"
  once all of them are. The commit page's Files heading says "You've viewed 1 of 4 counted", and each counted file ends
  in an eye that turns solid teal once you mark it Viewed. Generated files (cassettes, lock files, `db/schema.rb`,
  `db/structure.sql`, minified JavaScript) don't count. On a phone a commit row's finding marks and read count sit on a
  second line under its title.
- Ask Claude on selected lines sends the question and copies the prompt at once, and its thread reads as a
  conversation with a box for a follow-up, the same as a question on a finding.
- A commit whose remaining findings you finalized into your review gets its check and is no longer "Start here".
- The cards in the diff have Dismiss, Park and Write under your own findings, and Reply, Resolve and Ask under GitHub
  comments and the bots' findings.
- The Code tab's header names the method and class around the cited line and which version of the file it shows.
  "Ask about these lines" under the code starts a question that names the file, the lines and the commit.

## 0.19.1

- A finding's repro keeps its links to the published branch and run results when it is run again. Before, a re-run
  dropped the list of published branches, so the comment fell back to the spec pasted inline and publishing refused
  because the branch already existed. A repro whose spec changed since it was published is published again, as the
  next branch, instead of linking the old one.

## 0.19.0

- Every page has one bar saying where you are: "Finding 1 of 2 · commit 1 · file:line", "Commit 2 of 5", "File 1 of 9",
  with the up/down (left/right on commits and files) arrows. On a phone it is the top bar itself, with back; the
  hamburger and Your review icons are gone from it, and the crumb row is gone everywhere.
- Findings are numbered inside their commit, yours and external ones apart, as the commit page lists them. Next on a
  commit's last finding goes on to the next commit's first finding, or its page when it has none.
- The PR page lists each round and a "Questions to Claude" row with the Copy prompt button; a held line question has
  the button under it too.
- The top bar's progress shows a segment per finding, coloured by what happened to it.
- Every Copy prompt button shows a copy icon until it is copied.

## 0.18.0

- Ask Claude shows one conversation at a time: your questions as bubbles, Claude's answers beside the Claude mark,
  "Waiting for Claude" until it answers, and a box with a round Send at the bottom. Earlier conversations fold under
  "Asked before · n", next to New question. Send saves the question and copies the prompt for it and every held
  question in one click; a follow-up on an answered conversation sends it again.
- The finding shows "Asked Claude · n questions" under the comment, opening the conversation.
- A GitHub thread reads as messages: each author's avatar in a column, "author · time" over the text, and your reply
  as the last message, "You · reply, not posted yet".
- A reply or follow-up sent while Claude's answer arrived no longer drops that answer.

## 0.17.0

- The finding's Diff tab reads like GitHub's diff: removed and added lines, unchanged stretches folded into
  "⋯ lines a–b unchanged" rows that open in place, and a Changes / Whole file switch. This finding sits as a card at
  its line ("… raised it too" when a GitHub comment is on the same line), and the other findings on the file are
  cards linking to them. On phones the finding shows the hunk around its line and "Read the whole diff".
- The commit page keeps its overview in the centre and shows one file's diff in the side panel (below the overview
  on tablets), opening the first file with a finding; Files rows and the left column's files pick another, and Next
  file walks them.
- On phones the commit page ends with "Read the diff", which opens the diff one file at a time on its own page.

## 0.16.0

- Lists mark each item with its kind icon (issue, suggestion, nitpick, question, praise, blocking) and GitHub comments
  with the author's initial in their colour, instead of coloured dots. Lockfiles, cassettes, `db/schema.rb` and
  minified files show as "(generated)" in the file lists.
- A finding page leads with its label, tag and confidence as chips and its subject as the heading. Label, tag,
  confidence and subject are edited under "Edit details".
- Impact, Reproduction and Root cause are one-line rows that open in place.
- The side panel has four tabs: Diff, Code, Repro and Ask Claude. A code link in a finding into the PR's own repo
  opens the file in the Code tab around the cited lines, or whole; gem and other-repo links still open GitHub. On
  wide screens the Reproduction row opens the Repro tab, which holds the steps, the walk and the repro card.
- The comment card opens a composer in place: Save keeps the draft, Cancel puts back the text it opened with, and
  GitHub preview and Changes vs Claude's draft swap in place. Finalized, the card turns green with "Post on its own
  instead", and the bar's main button becomes Next finding.
- Accessibility fixes found by axe: the page declares its language; diff line numbers and header links are 24 px
  targets; code tables scroll by keyboard; author names and not-needed proof rungs meet AA contrast in both themes;
  the outdated-comment fold holds no link.
- Pages already published pick all this up with `publish --replace --page-only`, except the Code tab, which needs a
  rebuild (`build`, then `publish --replace`) to store the linked files. Until then code links open GitHub.

## 0.15.1

- Candidates Claude checked and ruled out while reviewing no longer count as your dismissals. The outcome bar, the
  top bar, the left column and To check leave them out; Your review ends with a closed "Ruled out by Claude" fold
  listing each one with its reason and Restore.
- A GitHub finding's title shows as plain text everywhere instead of the raw HTML comment or markdown it starts with.
- The commit page no longer repeats "Commit i of n" above its title, and the "To check · 0" link is gone when nothing
  is to check.
  Pages already published pick this up with `publish --replace --page-only`.

## 0.15.0

- The page opens on the pull request: its title, an outcome bar (in your review, posted, parked, dismissed, to
  decide), one row per commit with "Start here" on the first one left, rows for To check and Pushes, then Your review
  grouped into To decide, In your review, Posting on its own, Leaving, Replies and Parked. The top bar's count uses
  the same buckets.
- A finding that claims behaviour without a reproduction shows a "No reproduction" badge. You can still post it:
  the Post review prompt names it, and sync takes `--allow-unproven` with exactly those ids.
- The Submit card is replaced by a send panel: Summary, Comment / Approve / Block, "Copy prompt: Post review" and
  "Copy prompt: Sync as pending". Paste the prompt into a Claude session. Pasting Post review is your go: Claude posts
  only when the sync preview matches the prompt, and otherwise shows you the difference and waits. Nothing locks
  after a copy. The panel docks right from 1024 px and never folds; below that it is a bar at the bottom.
- Sync finalizes a finding when it matches your pending GitHub comment to it, and unlocks it again when that comment
  or the whole pending review goes away.
  Pages already published pick all this up with `publish --replace --page-only`.

## 0.14.0

- GitHub findings and your posted findings get the tile bar too: Dismiss or Restore, Resolve, Done or Reopen, Ask,
  and a reply button that writes, adds to your review or takes back the newest open reply. Resolve settles a thread
  still open on GitHub, so Mark done no longer shows beside it. Resolving is still page-only.
- The commit page opens on an overview: the title, sha, files and lines changed, Claude's read, then one row per
  finding, external finding and file. A row opens the finding or scrolls to the file's diff, which stays below.
- The left column opens only the commit on screen, into Findings, External findings and Files. Every other commit
  is one row with up to three dots for what still needs you.
- The crumb bar no longer repeats the pull request title, and shows its GitHub link only on narrow screens.
  Pages already published pick all this up with `publish --replace --page-only`.

## 0.13.1

- Unfinalize only unlocks a finding now; it stays in your review. In 0.13.0 it also took the finding out, so the next
  sync removed its comment from your pending GitHub review. Park or Dismiss takes a finding out.
- Include and Include all on Your review finalize what they add, and Remove unlocks what it takes out, so a finding
  in your review is always finalized. Dismiss unlocks too, so a restored finding comes back editable.
- Finalize waits until a dismissed finding is restored, as Park does. "Cancel posting now" shows on any finding set
  to post on its own, finalized or not.

## 0.13.0

- New layout at every width, from phone to desktop. A top bar holds the pull request, its progress and Your review.
  The commits and findings column folds into a slim bar, and below 1310 px it opens as a drawer over the page.
- On a finding, a side panel holds the Diff and Ask Claude tabs. From 1024 px it sits on the right and folds away;
  from 600 px it sits under the finding; on a phone the code and questions stay inline.
- Your own findings get a bar of tiles at the bottom: Dismiss, Park, Ask, Finalize and Write or Edit. Posted and
  GitHub findings keep their old buttons.
- Finalize now also puts the finding in your review, and Unfinalize takes it out again. "Add to review" is gone.
  "Post on its own" moves onto the comment of a finalized finding. Findings finalized on an older page are not in
  your review until you finalize them again; Your review lists them either way.
- Long file paths stay on one line, cut from the start, so the file name and line stay visible; hover for the whole
  path. Pages already published pick all this up with `publish --replace --page-only`.

## 0.12.1

- The finding page now renders markdown links in Explanation, and shows a rendered copy under the Impact, Reproduction
  steps and Root cause boxes when their text has a link. The boxes themselves stay editable plain text. Pages already
  published pick it up with `publish --replace --page-only`.

## 0.12.0

- A checked finding's page opens on the verdict and what decided it, then the proof ladder as numbered rungs (the
  spec's examples at the push where the finding was found and at the push it was checked at, the walk's
  screenshots, Claude's reading), then your call. The finding as written folds below.
- "Walk it anyway" and "Try writing one" on a rung ask Claude for a stronger proof through a question thread.
- One chip palette for verdicts and push kinds across the sidebar, To check, the finding page, Pushes and commit
  tabs, in both themes; the To check view, sidebar, commit view and Pushes page follow the design boards.

## 0.11.0

- Each sync records the pull request's pushes: when it was opened, every force-push from the GitHub timeline, and a
  plain push it sees, with the commits each push left and which of them are new, rebased or rewritten. Every
  version of a commit the page has seen is kept, so a force-push no longer loses the old diff.
- New Pushes page (`#changes-<from>..<to>`): pick any two pushes, or last push, since the last round, since your
  review, and see which commits changed in between. A rewritten commit opens with tabs that show only the lines
  that differ between its two versions.
- To check starts with "pushed since your last round" and the stack before and after.

## 0.10.0

- After a force-push, every finding, GitHub comment and question on a removed commit is shown on the commit that
  now holds its code, paired the way `git range-diff` pairs commits and followed by its line. The sidebar's "On
  rewritten commits" list is gone.
- When the code is gone, the item is marked outdated on the paired commit, with the code it was on; when nothing
  pairs it is listed under Outdated in the To check view.
- New `findings place --key <key> [--dry-run]`; `publish --replace` runs it unless `--no-place`. It only changes
  what the page shows: the item's own commit and line, and anything sync posts, stay as they were.

## 0.9.0

- Each finding and comment on the page is now draft, waiting, to check or done. The sidebar folds only the done
  ones ("N done" instead of "N handled"); a posted finding you are waiting on stays in view with a pill.
- A fix check asks for your call: Agree marks the finding done, Disagree keeps it to check and starts your answer in
  its question box. Mark done and Reopen replace "Back to handled". Done stays done when a later push brings a new
  check; a reply from someone else, or Reopen, brings it back.
- A new To check view (header link "To check · N") lists your findings to check with Claude's verdict and what it
  checked, then what you are waiting on, your drafts, and the done ones.
- A finding you filed with "Back to handled" counts as done until someone else replies or you reopen it.
- `fix plan` skips done findings, and `fix walk` and `fix record` refuse them until you reopen them. A thread
  resolved on GitHub is done until someone else replies.

## 0.8.0

- A round checks whether each of your findings is fixed at the new head with the strongest proof it allows: the
  repro spec re-run against the run that reproduced the bug, then a walk of the steps on the review app, then
  Claude's reading of the diff. The finding shows the verdict and what decided it, with each proof's evidence.
- A reading alone never says fixed: it says "looks fixed" or "looks not fixed". When two proofs disagree the
  finding says so and you decide.
- A round no longer re-runs repros in place, so the run that proved a bug is kept. `repro run --on fix` keeps
  its result beside the repro, per head.
- New commands: `fix plan` (what to check next), `fix walk` and `fix record`. Round verdicts remain for
  other people's comments.

## 0.7.0

- Claude no longer drafts comments or round replies. Each finding shows, in order, an explanation, its
  impact, the reproduction (steps, a walk on the review app with a screenshot per step, a spec repro), a
  root cause marked `proven`, `traced` or `hypothesis`, and the suggested fix. The comment box starts empty
  and you write the comment. "Include the fix in the comment" adds the suggestion block.
- Sync and the page hold a finding or reply with no written comment: nothing is posted, no repro branch is
  pushed for it, and the review is not submitted until you write it or take it out. A comment holding only a
  spec or fix block counts as empty.
- `findings edit` takes `--explanation-file`, `--root-cause-file`, `--root-cause-basis` and the walk record
  `--walked seen|not_seen --head <sha> --screenshot <img>...`.
- Pages built before this version keep their drafted comments and replies; approving an old drafted reply
  copies it into your reply.
- Action needed: if your own review skill writes findings, rename `discussion` to `explanation` (the old
  name is still read for now), and stop writing `draft_reply` in a round's `assess.json`: it is refused.

## 0.6.66

- Claude walks reproduction steps on the PR's review app before writing them, when its browser reaches the
  review app without a password being typed, and ends the steps with `Checked on the review app at <sha>: ...`.
  When the review app does not show what the finding claims, the steps say `Not seen on the review app` and
  the finding stays for the reviewer to judge. When it cannot walk them, the last line says
  `Not checked on the review app` and why. This covers reviews, rounds and "Ask for reproduction steps".

## 0.6.65

- Reproduction steps are written for the PR's review app. `build` and the new `review-page review-app <key>`
  find it from the PR's GitHub deployment of its head commit, never from a naming pattern; with none, they
  print why.
- `findings check`, the sync report and the page flag a `reproduced` finding that has no steps, steps that
  do not link the review app, and steps with credentials in a URL. A missing review app is flagged for the
  reviewer without failing `findings check`. These flags never block posting.
- "Ask for reproduction steps" asks for steps on the review app, and `repro run` prints the steps command
  after a reproduced verdict.
- A page built before this version learns its review app only when rebuilt (`build`, then
  `publish --replace`). Until then its findings with steps show "review app not looked up", which does not
  fail `findings check`.

## 0.6.64

- A spec path that exists only on a published repro branch now links at that repro's latest commit, when
  `findings link`, `answer` or a round runs with a review key. A spec in a repro that was never published
  stays plain text with the reason `unpublished repro`.

## 0.6.63

- Definitions link to their line: `Class#meth`, `Class.meth`, `` `#meth` `` with its class in the same
  sentence, `Class::CONST`, a backticked `CONST`, a backticked `snake_case` method defined in the finding's
  file or the PR's changed files, and CamelCase class names in plain prose. Each needs exactly one
  definition, otherwise it stays plain text. `Foo::Bar.call` still links `Foo::Bar` when the method is not
  defined in the repository.

## 0.6.62

- Short line references with no file name link now: `:40`, `:44-50`, `.html.erb:19`, `line 68`,
  `lines 22-28` and `template line 15`. The file comes from the same paragraph or the finding's own file
  (a thread's anchor file). When there is more than one, or the sentence has a backticked name, the cited
  lines must contain that name in exactly one file; otherwise the reference stays plain text with the reason
  `file unclear` or `no file named`.

## 0.6.61

- The "Reproduced by", "Checked by" and "Tried without the code by" line in a finding comment is plain
  text now, with no link to the repro commit. The run links below it are the way in: the affected-commit
  line opens the rendered `repro-runs/subject.md` page. A finding that already has a repro block keeps its
  old line until you untick and tick its repro checkbox, because sync leaves an existing block alone.

## 0.6.60

- Line references in a file the PR changed (`app/x.rb:12`) now link when the sentence says which version
  they mean: a commit sha in the same sentence, lines that read the same in the finding's commit, its parent
  and the head, or a backticked name that only one version's lines contain. Otherwise they stay plain text
  with the reason `version unclear`, which replaces `lines differ between the finding commit and head`.

## 0.6.59

- Superseded by 0.6.61 before release.

## 0.6.58

- `findings link --key <key> --page [--dry-run]` links code references on a page that is already published:
  finding text including `body` and `claude_body`, Claude's thread answers, and round evidence and reply
  drafts. It never touches what a reviewer wrote, GitHub comments, or posted or finalized findings, and a
  second run changes nothing. Run a private sync afterwards so pending comments get the linked bodies.
- `impact` is linked too, and `answer` and `round record` link their text before writing it. If linking
  fails they print `not linked: <reason>` and write the text as it was.

## 0.6.57

- `findings link` links gem constants (`Faraday::ConnectionFailed`, `Spree::RefundReason`) to their definition
  line on GitHub, at the exact version or revision `Gemfile.lock` pins. It finds the gem by indexing every public
  gem in the lockfile once, so it needs no config. The first run on a machine downloads them, about 150 MB for
  marketplace, and keeps only a small index under `~/.cache/framework-review-page/gems/`. Private gems (Sidekiq
  Enterprise) and network failures leave the reference as plain text with the reason.

## 0.6.56

- A finding's line is now a line of its own commit. `build` maps the head line in `findings.json` onto the
  finding's commit, so a later commit that inserts lines above no longer leaves it on the wrong line (`}` or
  a blank line). It refuses only when the number is a line of neither version.
- `publish --replace` re-anchors finding docs an older plugin saved on the wrong line, from the rebuilt page,
  and prints one line for each. It never moves dropped, finalized, GitHub, `--line`-edited, pending or
  posted findings. `findings reanchor` now saves lines on the commit it moves a finding to, and skips
  posted findings.
- When sync can't place a finding, the warning names the saved text, the commit, how often that text
  appears at the head, and the fix: the new `findings edit <key> <id> --line <head line>`.
- Action needed: on a page built before this version that sync warns about, rebuild it (`build`, then
  `publish --dir <dir> --replace`) before the next sync.

## 0.6.55

- Edits on the review page no longer get lost when you switch to GitHub preview or the change view
  right after typing. The page used to show the last saved copy until the save landed, and typing
  over that copy saved the old text over your edit. Edits to two fields of one finding within half
  a second now both save; the second used to cancel the first. Republish a page
  (`publish --replace --page-only`) to get the fix.

## 0.6.54

- `findings link` checks every link on GitHub before writing it, and leaves a reference as plain text when
  GitHub does not have that file at that commit (a commit that was never pushed, or was dropped after a
  force-push). The report gives the reason: `not on GitHub` or `could not check GitHub`.

## 0.6.53

- A finding's page now reads code, comment, Impact and reproduction, then the reproduction spec and the
  buttons that ask for steps or a spec. Impact used to sit above the code and the spec above the comment.

## 0.6.52

- The files, lines and classes a finding names now link to GitHub, in the posted comment as well as on the
  page: `spree/admin/x/_form.html.erb:64`, `player_controller.js lines 23-25`, `` `Product::PurgePagesJob` ``.
  A review and a round run `review-page findings link` before building. It links only what resolves to exactly
  one file, and line numbers only when the file is the same at the finding's commit and the head; anything else
  stays plain text. Gem and Ruby core classes are not linked yet.

## 0.6.51

- `review-page publish --key <key> --replace --page-only` puts this version's page code on an existing page
  and changes nothing else: its data, findings, threads and your edits stay as they are. Use it for a page
  built before 0.6.48, whose findings `build` now refuses because they lack `impact` and `behavior_claim`.

## 0.6.50

- A finding without reproduction steps, a spec that ran, or both gets a button for each one it
  lacks, above its comment: "Ask for reproduction steps" and "Ask for reproduction spec". Each holds
  a question for Claude that goes out with your next "Copy prompt" like any other: one asks for
  manual steps a user can follow in the UI, the other for a creative spec that proves the finding.
  Claude writes the steps into the finding's Reproduction steps, and the spec runs as a repro (only
  when `repro_on_request` is on).
- An Incomplete finding shows both buttons in an amber box that says why: Claude's spec could not
  run, Claude did not attempt one, or nothing has been tried yet.
- A review now checks every finding on an earlier commit against the PR's head before it builds
  the page. A finding a later commit fixed is listed as dropped, with "Fixed in <sha>" as the
  reason, and a note on the fixing commit when the fix belongs in the earlier one. A finding that is
  still true opens with "Still at head <sha>: ..." whenever a later commit touches the same code,
  so you no longer have to ask whether the next commit fixed it.

## 0.6.49

- Each file in a commit has a Viewed checkbox. Ticking it collapses that file's diff, and it stays
  collapsed across reloads and devices. If a force-push changes what the commit does to that file,
  the file opens again; a rebase that only moves line numbers keeps it collapsed.

## 0.6.48

- Every finding Claude writes now has an Impact: what it costs if the PR ships as is, and who it
  hurts. Praise needs none. It shows only on the page, where you can edit it, and never goes into
  the GitHub comment.
- Every finding says whether it claims behaviour (what the code does when it runs). A finding that
  does must show how to reproduce it: manual reproduction steps, or a spec repro that ran. A skipped
  repro, or one that could not run, does not count. Both show only on the page, and both are
  editable there.
- `review-page findings check <key>` lists the findings that claim behaviour without a
  reproduction, and `findings edit` adds the steps or corrects the claim. Reviews and rounds run
  the check after their repros, and a review's last line now reads
  `REPROS=<reproduced>/<attempted> INCOMPLETE=<n>`.
- Such a finding shows as Incomplete on the page, and "Post on its own" waits for a reproduction.
  `sync --apply public` refuses to post or submit it; `--apply private` still adds it to your pending
  review. Pages built before this version are not checked.
- Action needed: a review skill of your own that writes `findings.json` must now give every
  finding `impact` (except praise) and `behavior_claim`, or `findings merge` and `build` refuse it.

## 0.6.47

- Comments other people wrote on GitHub get a Resolve button next to Drop. Like Drop, it only files
  the comment under handled with a circled check and never touches GitHub. Threads resolved on GitHub
  show the same way.
- A new reply from someone else brings a dropped or resolved comment, or one of your posted comments,
  back to the top of its commit with a speech-bubble icon. "Back to handled" files it away again.
- Sync now records when each GitHub comment and reply was written. Pages published before this
  version keep their old page code.

## 0.6.46

- The sidebar shows each comment's state as a small icon left of its dot: a tray when it is in your
  review, a paper plane when it posts on its own, pause bars when parked, a cross when dropped, and a
  lock when finalized. The icon is amber while GitHub does not match yet, so the next sync changes it.
- Each commit lists what still needs you first. Finalized, posted, parked and dropped comments move
  into a "handled" section at the bottom of the commit, collapsed by default; the number next to the
  commit counts only what still needs you. Dropped findings now show there instead of being hidden.
- Comments other people wrote on GitHub get a Drop button, which moves them under handled. It only
  changes the page, never GitHub. Pages published before this version keep their old page code.

## 0.6.45

- The skill and `review-page help` no longer say the server always stops after 15 idle minutes: it keeps running while it watches your pages' pull requests, the default.

## 0.6.44

- The README links the updated walkthrough, and says the server keeps running while it watches your pages' pull requests.

## 0.6.43

- The copied questions prompt no longer ends with the commands to install the plugin.

## 0.6.42

- A thread that went through several rounds now shows one draft reply: the latest round's. Earlier
  rounds' drafts that never reached GitHub, and that you left unedited or dropped, no longer stack
  up under the finding. Replies you edited, added to your review or posted still show. Pages
  published before this version keep their old page code, so they still show every round's draft.

## 0.6.41

- Nothing changes in the plugin. The README's "When something goes wrong" now covers a marketplace
  `add` that fails over SSH or asks for a GitHub username, and an install that cannot find the plugin.

## 0.6.40

- The install line in the copied questions prompt now adds the marketplace by its https URL. The
  short `Noah-Silvera/pr-review-page` form clones over SSH, which fails for anyone without a GitHub SSH
  key; the https URL works with a `gh` login.

## 0.6.39

- Guided setup now offers to keep Claude Code's auto-update on for the marketplace you installed this
  plugin from, so new versions arrive by themselves at your next session instead of waiting for you
  to run `/plugin update`. Answer yes and `review-page config set auto_update yes` turns it on right
  away and turns it back on at each session start if something switched it off. Left unset, nothing
  is touched.
- If you set up an earlier version, setup asks you about it once.

## 0.6.38

- The copied questions prompt now carries the questions themselves: each one's thread id, file,
  lines, commit (and finding, when it is about one) and the text asked, so a session can see what
  it is answering before it runs anything. It opens by saying these are questions the user asked
  on a review page built by the framework-review-page plugin.
- The prompt no longer links to the page or suggests `REVIEW_SITE_URL`: the link only works for
  the person whose server holds the page.

## 0.6.37

- "Copy prompt" now copies a prompt that a fresh session can act on, even one that has never
  seen the plugin: it names the repository, the PR and its GitHub link, says the questions come
  from the framework-review-page plugin, and gives the commands to list and answer them, plus how
  to install the plugin if the command is missing. When the page is served by a review page
  server, the prompt also links to the page and says to point the commands at that server with
  `REVIEW_SITE_URL` when the session's own server does not have the review. If the browser refuses to copy, the prompt stays on the page in a box you
  can copy from until you close it.

## 0.6.36

- When several review skills report the same problem in different words, the review now combines
  them into one finding instead of showing a card for each. The page shows "found by A + B" on the
  combined finding, and an "also reported by" line for each report that was folded in, with its
  own subject. Only findings on nearby lines of the same file and commit, reported by different
  skills, are considered, and only when Claude judges them to have the same cause and the same fix.

## 0.6.35

- The first session you start after an update now restarts the review page server when it is
  installed as a service and still stamped with an older plugin version, and tells Claude so. It
  also reports a setup or upgrade that is due, once per plugin version, so Claude asks you about
  the new settings at the start of that session instead of waiting for a review command. Neither
  happens in an unattended run. Claude Code has no hook that runs at the moment of `/plugin update`,
  so the restart waits for the next session start.

## 0.6.34

- The pinned review page server is now 0.2.0, which is the build that holds a review request for
  `dispatch.review_settle` before reviewing (0.6.33 added the setting but still pinned 0.1.0, which
  does not know it). Action needed: run `serve restart` after updating so the new server runs.

## 0.6.33

- A review request now has to stand for 30 minutes before the server starts a review for it, so a
  request that is withdrawn within that time starts nothing. Withdrawing it and asking again
  restarts the wait. Change the wait with `config set dispatch.review_settle <seconds>` (0 = no
  wait). Needs the new server build; `serve restart` after updating.

## 0.6.32

- The review page sidebar now lists every open question you asked Claude, including ones asked
  from a finding's Ask box, with a pill for its state: to send, waiting for Claude, or answered
  and not yet resolved. A line under the "Commits and comments" heading counts them by state.
  Resolved questions stay out of the sidebar.
