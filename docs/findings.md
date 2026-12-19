# Findings

`findings.json` is what a review hands the plugin. Whatever reviews the pull request, a code
review tool, a skill of your own or a person, only has to write this file; `review-page build
--findings findings.json` checks it and builds the page from it. The plugin never decides what
a finding says.

## The file

```json
{
  "pr": { "repo": "owner/name", "number": 123 },
  "commits": [{ "sha": "<full sha>", "verdict": "one line on the commit" }],
  "findings": [{
    "id": "f1",
    "commit": "<full sha of the PR commit that last touched the line>",
    "label": "issue",
    "tag": "blocking",
    "confidence": "verified",
    "file": "app/models/order.rb",
    "line": 42,
    "subject": "One line naming the problem",
    "explanation": "What is happening, for the reviewer.",
    "impact": "What it costs if the PR ships as is, and who it hurts.",
    "behavior_claim": true
  }],
  "dropped": [{ "subject": "Something considered and rejected", "reason": "why" }]
}
```

## Top level

| Key | Required | Rule |
|---|---|---|
| `pr.repo` | yes | `owner/name` |
| `pr.number` | yes | an integer |
| `commits` | no | one entry per PR commit the review has a word on: an object with `sha` and a one-line `verdict` |
| `findings` | no | the list below; an empty list builds a page with no findings |
| `dropped` | no | what the review considered and rejected, each with `subject` and `reason` |

`build` refuses a file without `pr`, and a `commits` entry that is not an object or has no `sha`,
naming the field, the entry's index and the file.

## A finding

| Field | Required | Rule |
|---|---|---|
| `id` | yes | matches `[a-z0-9-]+`, unique in the file |
| `commit` | yes | the PR commit that last touched `file:line` (`git blame` at the PR head) |
| `file` | yes | a path in the repository |
| `line` | yes | a positive integer, a line of the PR's head; `build` maps it onto `commit`'s version of the file |
| `label` | yes | `issue suggestion nitpick question thought praise chore commit` |
| `tag` | yes | `blocking non-blocking if-minor deferred pre-existing`; `pre-existing` marks a problem already on the base branch that the PR does not cause: its comment must say so with the `(pre-existing)` decoration (`**issue (pre-existing):**`), and nobody is asked to fix it in the PR |
| `deferred_to` | no | a non-empty string, only with the `deferred` tag (for example `layer 3`) |
| `confidence` | yes | `verified plausible reproduced not_reproduced`; `verified` only when checked against the code |
| `subject` | yes | one line naming the problem |
| `explanation` | yes | a short account of what is happening |
| `impact` | yes, except on `praise` | what it costs if the PR ships as is, and who is affected |
| `behavior_claim` | yes | `true` when the finding claims what the code does when it runs (an error, a wrong value, a race, a query count, a security hole); `false` for naming, structure, design, style, docs, test shape and questions |
| `reproduction_steps` | no | a string: manual steps to see the behaviour, with what you see and what you should see |
| `reproductions` | no | what was run to show the finding is real; the format is `docs/reproductions.md` |
| `root_cause` | no | a string; needs `root_cause_basis` |
| `root_cause_basis` | with `root_cause` | `traced` or `hypothesis`; `proven` only when the finding carries a reproduction with the verdict `reproduced` |
| `suggestion` | no | the suggested fix, in prose |
| `suggestion_code` | no | the full replacement line(s); the reviewer can add it to the comment as a suggestion block |
| `ask_starters` | no | one to three questions of at most 140 characters each, shown as buttons that fill the Ask Claude box |
| `fingerprint` | no | written by `review-page findings export`: the page doc's identity, kept so a replace accepts a subject the reviewer edited; a review never writes it |

A file that still says `discussion` instead of `explanation` is read as `explanation`.

`explanation`, `impact`, `reproduction_steps` and `root_cause` are markdown, and the page renders
them. Write them to be read at a glance: put every identifier, path, method and literal in
backticks; put snippets in fenced blocks with a language; use bullets for several consequences,
affected groups or steps (a numbered list for ordered steps); make the one thing the reader must
not miss **bold** and use *italic* sparingly; leave a blank line between paragraphs; add a header
only to a field long enough to need one.

Nothing in a finding is posted to GitHub by itself. The comment is what the reviewer writes on
the page; `suggestion_code` and a reproduction go into it only when the reviewer ticks them.

## Checking a file

`review-page build --findings findings.json` exits 1 and lists every problem: a field out of
its values, a missing required field, a duplicate id, a `proven` basis with nothing reproduced.
With a terms file configured (`terms_file`), it also refuses a finding that names something the
repository never mentions but the terms file lists; reword it and build again.

When the repository's `reproductions` key is on, a finding with `behavior_claim: true` and
neither reproduction steps nor a reproduction that ran is listed by `review-page findings check
<key>`, and `sync --apply public` refuses to post it unless `--allow-unproven` names it.

## Adapters

`review-page findings from-code-review --input report.json --repo owner/name --pr 123 --out
findings.json` is one adapter: it turns a code review report (a JSON array of items, or an object with a `findings` array of
them; items with `file`, `line`, `short_summary`, `summary`, `failure_scenario`, `category`,
`verdict`) into this file. `CONFIRMED`
becomes `verified` and anything else `plausible`, with a warning that counts the findings that had no
`verdict`; a `correctness`, `bug` or `security` category (or
none) is an `issue` and the rest are `suggestion`s; each `commit` comes from `git blame` in the current
checkout, or from `jj file annotate` at the head in a jj workspace without git. Any other review tool can have its own adapter, or write the file directly.
