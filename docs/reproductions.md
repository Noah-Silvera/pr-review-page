# Reproductions

A reproduction is anything that was run to show a finding is real: a test on a branch, a
script, a walk through a review app. The plugin does not run reproductions unless you set
up its built-in runner (below). Your agents do, the way your repository and your agent rules say, and record the result in the
finding's `reproductions` list in `findings.json`. The review page only shows what is
recorded there.

## The format

```json
{
  "id": "f1",
  "reproductions": [
    {
      "name": "request-spec",
      "title": "Request spec for the cart total",
      "verdict": "reproduced",
      "summary": "The total is charged twice at the PR head and once at its base.",
      "command": "bin/rspec spec/requests/cart_total_spec.rb",
      "files": [{ "path": "spec/requests/cart_total_spec.rb", "text": "it 'charges once' do\n  ...\nend\n" }],
      "head": "9f2c1e7a",
      "runs": [
        { "label": "PR head", "commit": "9f2c1e7a", "expected": "pass", "result": "fail", "note": "charged 2 times", "log": "..." },
        { "label": "base", "commit": "41ab0d3", "expected": "pass", "result": "pass" },
        { "label": "review app", "url": "https://pr-7.example.com/cart", "result": "fail", "screenshots": ["shots/cart.jpg"] }
      ],
      "links": [{ "label": "CI run", "url": "https://ci.example.com/runs/1" }],
      "comment": "Anything else the reviewer should know."
    }
  ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `name` | yes | Unique within the finding: lowercase letters, digits and `-`, up to 40 characters. `runner` is the built-in runner's. |
| `title` | yes | What was run, in a few words. |
| `verdict` | yes | `reproduced`, `not_reproduced`, `could_not_check` or `not_attempted`. |
| `reason` | for `could_not_check` and `not_attempted` | Why it could not run or was not tried. |
| `summary`, `command`, `comment` | no | Text shown on the page. |
| `files` | no | `[{path, text}]`: the files the reproduction added, shown as code. |
| `head` | no | The commit sha the reproduction was written against. |
| `runs` | at least one for `reproduced` and `not_reproduced` | Each run of the reproduction. |
| `links` | no | `[{label, url}]`, `https://` only. |
| `runner` | no | An object the built-in runner keeps for itself (its control run, removal checks, published branches). Other readers ignore it. |

A run has a `label`, a `result` (`pass`, `fail` or `error`, where `error` means it crashed
before it could pass or fail), and optionally:

- `expected`: `pass` or `fail`, what the run should give once the finding is fixed.
- One target: a `commit` sha, or a `url` (`https://`) for a run against a deployed app.
- `note` and `log`: text. The log is folded on the page.
- `screenshots`: paths to `.png`, `.jpg`, `.jpeg` or `.webp` files, relative to the
  findings file, each at most 800 KB.

## After publishing

A reproduction can be added to a published page, or replaced, without rebuilding it:

```sh
review-page reproduction put <owner/repo/n> <finding id> --file reproduction.json
```

The file holds one entry of the list above; its screenshot paths are relative to the file.
The new findings of a follow-up round (`round record --findings`) carry their
reproductions the same way as `findings.json`.

Once the author pushes a fix, re-run the reproduction at the new head and record what it
gave:

```sh
review-page reproduction fix <owner/repo/n> <finding id> --head <sha> --result fixed|partly|not_fixed|cant_tell [--name <name>] [--note <text>]
```

`fix plan` asks for this when a finding has a reproduced reproduction and no result at the
head, and `fix record` uses the results as its strongest proof: when several reproductions
have one, they all have to say `fixed` for the finding to count as fixed.

A walk through the review app recorded with `review-page findings edit <owner/repo/n> <id>
--walked seen|not_seen --head <sha> --screenshot <step 1> ...` is a reproduction too: it is
named `walk`, is `reproduced` when the walk showed the problem, and has one run on the review
app holding the screenshots. A walk with no browser in it, such as requests to an API, gives
`--transcript <file>` instead: the saved requests and responses (at most 100 KB) become the
run's `log`. It takes one or the other, never both. Recording a walk again replaces it.

`review-page review show <owner/repo/n> --json` prints what a producer needs to run its
reproductions: the PR's head, base and merge base, its commits, each finding with its
reproductions, and the review's checkout.

## The reproduction rule

A repository can require evidence for findings that claim behaviour. With the rule on, such a
finding needs reproduction steps or a reproduction that ran before it posts: `findings check`
lists the ones that lack it, the page marks them Incomplete, and `sync --apply public` refuses
them unless the reviewer's go names them. The rule is off by default. Turn it on per
repository:

```sh
review-page config set --repo <owner/repo> reproductions yes
```

The page takes the setting when it is built, so a page built before you change it keeps the
rule it had.

## What the plugin does with it

- `review-page findings merge`, `findings combine`, `findings link` and `build` check the
  format and refuse a findings file that breaks it. Merging and combining findings keep every reproduction;
  a second one with the same name gets `-2` added.
- `root_cause_basis: proven` is accepted when the finding has a reproduction with the
  verdict `reproduced`.
- Publishing writes each reproduction to the page as its own record, with its screenshots
  embedded, and checks its text against your local terms like the rest of the finding.
- The page shows each reproduction under the finding's Repro tab: the verdict, the
  command, the files, each run with its target and result, the screenshots and the links.

## The built-in runner

For a reproduction that is a file run at old commits, the plugin has an optional runner,
`review-page repro`, set up per repository (the skill's "Set up reproductions"). It puts the
file at its path in a checkout of each commit, runs the repository's test command or the
reproduction's own command, and judges the run from a JUnit report, the exit status or, for
RSpec projects, RSpec's JSON report.

`repro upload` writes each finding's result as a reproduction named `runner`
(`reproduction/<id>-runner`): its runs, its fix re-runs as the `fix` map and its published
branches as links. What only the runner needs (the control run, removal checks, the branch it
can publish) sits in the entry's `runner` object. The page shows it as its own card beside the
finding's other reproductions. Pages from before 1.3.0 hold the runner's record as
`repro/<id>`, which nothing reads from 2.0.0 on. `review-page repro migrate --key <key>` (or
`--all`) moves those records to the new docs: without `--apply` it only prints what it would
write, and it refuses a record that names another finding, fails the entry checks or differs from
an existing runner doc.
