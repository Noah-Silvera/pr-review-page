require 'minitest/autorun'
require_relative '../store'
require_relative '../sync'
require_relative 'fake_github'

class FakePublisher
  P = 'p' * 40
  C = 'c' * 40
  attr_reader :calls
  attr_accessor :preview_error, :publish_error, :removal

  def initialize
    @calls = []
  end

  def preview(number, fid)
    @calls << [:preview, number, fid]
    raise GenerateReviewArtifact::ReproPublisherError, preview_error if preview_error

    return removal_preview(number, fid) if removal

    { 'branch' => "alice/repro/#{number}/#{fid}-1", 'sha' => P, 'parent' => C, 'title' => 'Show the total is off', 'verdict' => 'reproduced',
      'message' => "Show the total is off\n\nRan subject.\n", 'commit_url' => "https://github.com/acme/shop/commit/#{P}",
      'runs' => { 'subject' => { 'commit' => C, 'status' => 'failed' } },
      'files' => [{ 'path' => 'spec/x_spec.rb', 'url' => "https://github.com/acme/shop/blob/#{P}/spec/x_spec.rb?plain=1" },
                  { 'path' => 'repro-runs/subject.md', 'url' => "https://github.com/acme/shop/blob/#{P}/repro-runs/subject.md?plain=1" }] }
  end

  def removal_preview(number, fid)
    { 'branch' => "alice/repro/#{number}/#{fid}-1", 'sha' => P, 'parent' => C, 'title' => 'Show the total is fine', 'verdict' => 'reproduced',
      'message' => "Show the total is fine\n\nRan subject.\n", 'commit_url' => "https://github.com/acme/shop/commit/#{P}",
      'removal' => { 'sha' => 'r' * 40, 'title' => 'Remove the rounding', 'commit_url' => "https://github.com/acme/shop/commit/#{'r' * 40}" },
      'runs' => { 'subject' => { 'commit' => C, 'status' => 'passed' }, 'unchanged' => { 'commit' => C, 'status' => 'failed' } },
      'files' => [{ 'path' => 'spec/x_spec.rb', 'url' => "https://github.com/acme/shop/blob/#{P}/spec/x_spec.rb?plain=1" },
                  { 'path' => 'repro-runs/subject.md', 'url' => "https://github.com/acme/shop/blob/#{P}/repro-runs/subject.md?plain=1" },
                  { 'path' => 'repro-runs/unchanged.md', 'url' => "https://github.com/acme/shop/blob/#{P}/repro-runs/unchanged.md?plain=1" }] }
  end

  RUN_NAMES = { 'subject' => 'affected commit', 'unchanged' => 'affected commit, as it is' }.freeze

  def run_name(label, removal:) = removal && label == 'subject' ? 'affected commit, code removed' : RUN_NAMES.fetch(label, label)

  def site_record(record, repo_url:) = record.merge('run_files' => record['runs'].reject { |label, run| label == 'x' || run.nil? }.transform_values { "# #{repo_url}\n" })

  def publish(number, fid, sha)
    @calls << [:publish, number, fid, sha]
    raise GenerateReviewArtifact::ReproPublisherError, publish_error if publish_error

    SyncTest.repro_record.merge('published' => [{ 'sha' => sha, 'branch' => "alice/repro/#{number}/#{fid}-1" }])
  end
end

class SyncTest < Minitest::Test
  FILE = "a\nb\ntarget\nc\n".freeze
  PATCH = "@@ -1,3 +1,4 @@\n a\n b\n+target\n c".freeze

  APP = 'https://qa-pr-7.example.com'.freeze
  STEPS = "1. Open #{APP}/cart".freeze

  def finding(**overrides)
    { 'id' => 'f1', 'source' => 'claude', 'file' => 'app.rb', 'line' => 3, 'line_text' => 'target', 'commit' => 'h1',
      'decision' => 'open', 'body' => 'claude text', 'claude_body' => 'claude text', 'label' => 'issue', 'subject' => 's' }.merge(overrides)
  end

  def pending_comment(**overrides)
    { 'id' => 'N1', 'databaseId' => 1, 'path' => 'app.rb', 'line' => 3, 'body' => 'my text', 'review' => 'R1',
      'state' => 'PENDING', 'author' => 'viewer', 'commit' => 'h1' }.merge(overrides)
  end

  def sync(findings:, gh: {}, assess: {}, gh_reply: {}, comments: [], submit: nil, snapshot: nil, texts: { 'app.rb' => FILE }, apply: nil, confirm: nil, terms: [], repro: {}, reproductions: {}, empty_reviews: [], hidden: [], resolved: [], review_app: { 'url' => "#{APP}/" }, publisher: (@publisher ||= FakePublisher.new), allow_unproven: [], patch: PATCH, rule: nil, runner_docs: {}, issue_comments: [])
    @github = FakeGitHub.new(comments:, issue_comments:, texts:, patches: { 'app.rb' => patch }, empty_reviews:, hidden:, resolved:)
    store = GenerateReviewArtifact::Store.new(meta: { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'head_sha' => 'h1', 'review_app' => review_app, 'reproductions' => rule }.compact },
                                       findings: findings.to_h { [it['id'], it] }, gh:, assess:, gh_reply:, submit:, snapshot:, repro:, reproductions:, runner_docs:)
    GenerateReviewArtifact::Sync.new(store, @github, clock: -> { 'now' }, terms:, publisher:).run(apply:, confirm:, allow_unproven:)
  end

  def kinds(result) = result['plan']['actions'].map { it['kind'] }

  def test_links_my_pending_comment_on_the_same_line_and_takes_its_text
    result = sync(findings: [finding], comments: [pending_comment])

    assert_empty kinds(result)
    assert_equal 'approved', result['docs']['findings/f1']['decision']
    assert_equal 'my text', result['docs']['findings/f1']['body']
    assert_equal 'pending', result['docs']['gh/f1']['state']
  end

  def test_a_matched_pending_comment_finalizes_its_finding
    result = sync(findings: [finding], comments: [pending_comment])

    assert_equal [true, 'now'], result['docs']['findings/f1'].values_at('finalized', 'finalized_at')
  end

  def test_approved_finding_joins_a_new_pending_review_on_apply_private
    result = sync(findings: [finding('decision' => 'approved')], apply: 'private')

    assert_equal %w[addPullRequestReview addPullRequestReviewThread], @github.mutations
    assert_empty kinds(result)
    assert_equal 'pending', result['docs']['gh/f1']['state']
    assert_equal 'claude text', result['docs']['gh/f1']['body_synced']
  end

  def test_a_line_outside_the_diff_becomes_a_file_level_comment
    result = sync(findings: [finding('decision' => 'approved', 'line' => 5, 'line_text' => 'far')], texts: { 'app.rb' => "#{FILE}far\n" })
    action = result['plan']['actions'].first

    assert_equal ['FILE', 5], action.values_at('subject_type', 'line')
    assert_match(/\ALine 5:\n\n/, action['body'])
  end

  def test_a_pre_existing_finding_outside_the_diff_keeps_its_label_ahead_of_the_line
    body = "**issue (pre-existing):** Already on main.\n\nMore."
    result = sync(findings: [finding('decision' => 'approved', 'tag' => 'pre-existing', 'body' => body, 'line' => 5, 'line_text' => 'far')],
                  texts: { 'app.rb' => "#{FILE}far\n" })

    assert_equal "**issue (pre-existing):** Line 5:\n\nAlready on main.\n\nMore.", result['plan']['actions'].first['body']
  end

  def test_a_pre_existing_finding_whose_comment_does_not_say_so_is_held
    result = sync(findings: [finding('decision' => 'approved', 'tag' => 'pre-existing')])

    assert_empty kinds(result)
    assert_match(/f1: is tagged pre-existing but its comment does not say so/, result['plan']['problems'].first)
  end

  def test_a_finding_in_a_file_the_pull_request_does_not_touch_is_a_problem_not_a_comment
    result = sync(findings: [finding('decision' => 'approved', 'file' => 'other.rb')], texts: { 'app.rb' => FILE, 'other.rb' => FILE })

    assert_empty kinds(result)
    assert_match(/f1: other.rb is not part of this pull request.*review summary/, result['plan']['problems'].first)
  end

  def test_a_line_inside_the_diff_stays_inline
    assert_equal 'LINE', sync(findings: [finding('decision' => 'approved')])['plan']['actions'].first['subject_type']
  end

  def test_a_line_that_moved_at_the_head_is_found_again
    result = sync(findings: [finding('decision' => 'approved')], texts: { 'app.rb' => "new\na\nb\ntarget\nc\n" })

    assert_equal 4, result['plan']['actions'].first['line']
  end

  def test_a_line_gone_at_the_head_is_a_problem_not_an_action
    result = sync(findings: [finding('decision' => 'approved')], texts: { 'app.rb' => "a\nb\nc\n" })

    assert_empty kinds(result)
    assert_match(/saved by an older plugin/, result['plan']['problems'].first)
  end

  EDIT = 'review-page findings edit acme/shop/7 f1 --line <head line>'.freeze

  def test_a_commit_basis_finding_whose_text_is_nowhere_at_the_head_says_so
    result = sync(findings: [finding('decision' => 'approved', 'line_basis' => 'commit', 'line_text' => 'gone')])

    assert_empty kinds(result)
    assert_equal ["f1: app.rb:3 at h1 (`gone`) appears nowhere in the PR head, so it can't be placed; choose its head line with `#{EDIT}`"], result['plan']['problems']
  end

  def test_a_commit_basis_finding_whose_text_is_repeated_at_the_head_says_how_often
    result = sync(findings: [finding('decision' => 'approved', 'line_basis' => 'commit', 'line' => 1)], texts: { 'app.rb' => "a\ntarget\nb\ntarget\n" })

    assert_empty kinds(result)
    assert_equal ["f1: app.rb:1 at h1 (`target`) appears 2 times in the PR head, so it can't be placed; choose its head line with `#{EDIT}`"], result['plan']['problems']
  end

  def test_a_legacy_finding_that_fails_to_relocate_points_at_the_rebuild
    result = sync(findings: [finding('decision' => 'approved')], texts: { 'app.rb' => "a\nb\nc\n" })
    problem = result['plan']['problems'].first

    assert_equal "f1: app.rb:3 was saved by an older plugin and may point at the wrong line; rebuild the page (`review-page build` then `review-page publish --dir <dir> --replace`) to re-anchor it, or choose its head line with `#{EDIT}`", problem
    refute_match(/edit it on the finding page/, problem)
  end

  def test_a_restored_candidate_is_placed_on_its_head_line
    result = sync(findings: [finding('decision' => 'approved', 'commit' => nil, 'line_basis' => 'head')], texts: { 'app.rb' => "new\n#{FILE}" })

    assert_equal [4], result['plan']['actions'].map { it['line'] }
    assert_empty result['plan']['problems']
  end

  def test_a_restored_candidate_whose_text_left_the_head_says_so
    result = sync(findings: [finding('decision' => 'approved', 'commit' => nil, 'line_basis' => 'head', 'line_text' => 'gone')])

    assert_empty kinds(result)
    assert_equal ["f1: app.rb:3 (`gone`) appears nowhere in the PR head, so it can't be placed; choose its head line with `#{EDIT}`"], result['plan']['problems']
  end

  def test_a_commit_basis_finding_is_placed_by_following_its_commit_to_the_head
    texts = { ['app.rb', 'c1'] => FILE, ['app.rb', 'h1'] => "new\n#{FILE}" }
    result = sync(findings: [finding('decision' => 'approved', 'commit' => 'c1', 'line_basis' => 'commit')], texts:)

    assert_equal [4], result['plan']['actions'].map { it['line'] }
    assert_empty result['plan']['problems']
  end

  def test_a_commit_basis_finding_links_to_my_pending_comment_on_its_head_line
    texts = { ['app.rb', 'c1'] => FILE, ['app.rb', 'h1'] => "new\n#{FILE}" }
    result = sync(findings: [finding('commit' => 'c1', 'line_basis' => 'commit')], comments: [pending_comment('line' => 4)], texts:)

    assert_equal 'pending', result['docs']['gh/f1']['state']
  end

  def test_a_page_edit_to_a_pending_comment_is_pushed
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'edited')], gh:, comments: [pending_comment], apply: 'private')

    assert_equal %w[updatePullRequestReviewComment], @github.mutations
    assert_equal 'edited', result['docs']['gh/f1']['body_synced']
  end

  def repro_block(spec) = "<!-- repro:start f1 -->\n<details><summary>Reproduction</summary>\n\n```rb\n#{spec}\n```\n\n</details>\n<!-- repro:end f1 -->"

  def test_a_repro_block_appended_on_the_page_is_pushed
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    body = "my text\n\n#{repro_block('it { expect(1).to eq 1 }')}"
    result = sync(findings: [finding('decision' => 'approved', 'body' => body)], gh:, comments: [pending_comment], apply: 'private')
    call = @github.calls.find { it.first == 'updatePullRequestReviewComment' }

    assert_equal %w[updatePullRequestReviewComment], @github.mutations
    assert_equal body, call.last[:body]
    assert_equal body, result['docs']['gh/f1']['body_synced']
  end

  def test_a_local_term_in_a_repro_block_refuses_the_apply
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    body = "my text\n\n#{repro_block('visit "https://internal-host.example/x"')}"
    assert_raises(GenerateReviewArtifact::Sync::Refused) do
      sync(findings: [finding('decision' => 'approved', 'body' => body)], gh:, comments: [pending_comment], apply: 'private', terms: ['internal-host'])
    end

    assert_empty @github.mutations
  end

  def test_a_github_edit_is_pulled_into_the_page
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'old' } }
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'old')], gh:, comments: [pending_comment])

    assert_empty kinds(result)
    assert_equal 'my text', result['docs']['findings/f1']['body']
  end

  def test_edits_on_both_sides_are_reported_and_left_alone
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'old' } }
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'page edit')], gh:, comments: [pending_comment])

    assert_empty kinds(result)
    assert_match(/edited both/, result['plan']['problems'].first)
  end

  def test_taking_a_finding_out_deletes_its_pending_comment
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    result = sync(findings: [finding('body' => 'my text')], gh:, comments: [pending_comment], apply: 'private')

    assert_equal %w[deletePullRequestReviewComment], @github.mutations
    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_empty result['plan']['problems']
  end

  def test_a_comment_deleted_on_github_reopens_the_finding
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    result = sync(findings: [finding('decision' => 'approved')], gh:)

    assert_equal 'open', result['docs']['findings/f1']['decision']
    assert_empty kinds(result)
  end

  def on_github_in(review_id) = { 'f1' => on_github['f1'].merge('review_id' => review_id) }
  def my_review(state = 'PENDING') = [{ 'id' => 'R1', 'state' => state }]

  def test_a_comment_deleted_on_github_from_a_review_that_still_exists_drops_the_finding
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'my text', 'reason' => 'why')], gh: on_github_in('R1'), empty_reviews: my_review)

    assert_equal 'dropped', result['docs']['findings/f1']['decision']
    assert_equal 'now', result['docs']['findings/f1']['deleted_on_github_at']
    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_equal 'f1: you deleted its pending comment on GitHub; dropped', result['plan']['problems'].first
    assert_empty kinds(result)
  end

  def test_a_post_now_finding_whose_comment_was_deleted_is_dropped_too
    result = sync(findings: [finding('decision' => 'post_now')], gh: on_github_in('R1'), empty_reviews: my_review)

    assert_equal 'dropped', result['docs']['findings/f1']['decision']
  end

  def test_a_comment_deleted_before_the_review_was_submitted_still_drops_the_finding
    result = sync(findings: [finding('decision' => 'approved')], gh: on_github_in('R1'), empty_reviews: my_review('COMMENTED'))

    assert_equal 'dropped', result['docs']['findings/f1']['decision']
  end

  def test_a_comment_the_read_missed_but_node_lookup_finds_is_left_alone
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'my text')], gh: on_github_in('R1'), comments: [pending_comment], hidden: ['N1'], empty_reviews: my_review)

    assert_nil result['docs']['findings/f1']
    assert_nil result['docs']['gh/f1']
    assert_empty result['plan']['problems']
  end

  def test_a_comment_gone_after_a_failed_removal_write_back_clears_the_link_quietly
    result = sync(findings: [finding('decision' => 'open')], gh: on_github_in('R1'), empty_reviews: my_review)

    assert_nil result['docs']['findings/f1']
    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_empty result['plan']['problems']
  end

  def test_a_discarded_review_sets_the_finding_back_to_open
    result = sync(findings: [finding('decision' => 'approved')], gh: on_github_in('R1'))

    assert_equal 'open', result['docs']['findings/f1']['decision']
    assert_nil result['docs']['findings/f1']['deleted_on_github_at']
    assert_match(/f1: its GitHub comment is gone/, result['plan']['problems'].first)
  end

  def test_a_discarded_review_unlocks_its_finding
    result = sync(findings: [finding('decision' => 'approved', 'finalized' => true, 'finalized_at' => 't0')], gh: on_github_in('R1'))

    assert_equal [false, nil], result['docs']['findings/f1'].values_at('finalized', 'finalized_at')
  end

  def test_a_pending_comment_deleted_on_github_unlocks_its_finding
    result = sync(findings: [finding('decision' => 'approved', 'finalized' => true, 'finalized_at' => 't0')], gh: on_github_in('R1'), empty_reviews: my_review)

    assert_equal ['dropped', false, nil], result['docs']['findings/f1'].values_at('decision', 'finalized', 'finalized_at')
  end

  def test_a_parked_finding_whose_comment_was_deleted_is_not_dropped
    result = sync(findings: [finding('decision' => 'approved', 'parked' => true)], gh: on_github_in('R1'), empty_reviews: my_review)

    assert_nil result['docs']['findings/f1']
    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_empty result['plan']['problems']
  end

  def test_a_parked_approved_finding_is_not_added
    result = sync(findings: [finding('decision' => 'approved', 'parked' => true)])

    assert_empty kinds(result)
    assert_match(/^parked \(left out of your review\): f1$/, result['report'])
  end

  def test_parking_a_pending_finding_removes_its_comment_and_keeps_its_decision_and_text
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'my text', 'parked' => true)], gh: on_github, comments: [pending_comment], apply: 'private')

    assert_equal %w[deletePullRequestReviewComment], @github.mutations
    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_nil result['docs']['findings/f1']
    assert_empty result['plan']['problems']
  end

  def test_a_parked_finding_whose_comment_is_gone_keeps_its_decision
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'my text', 'parked' => true)], gh: on_github)

    assert_equal({ 'state' => 'none' }, result['docs']['gh/f1'])
    assert_nil result['docs']['findings/f1']
    assert_empty result['plan']['problems']
  end

  def test_a_parked_finding_edited_on_both_sides_is_not_removed
    gh = { 'f1' => on_github['f1'].merge('body_synced' => 'old') }
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'page edit', 'parked' => true)], gh:, comments: [pending_comment])

    assert_empty kinds(result)
    assert_match(/f1: edited both/, result['plan']['problems'].first)
  end

  def test_a_parked_post_now_is_neither_posted_nor_a_problem
    assert_empty kinds(sync(findings: [finding('decision' => 'post_now', 'parked' => true)]))

    result = sync(findings: [finding('decision' => 'post_now', 'body' => 'my text', 'parked' => true)], gh: on_github, comments: [pending_comment])
    assert_equal %w[remove_from_review], kinds(result)
    assert_empty result['plan']['problems']
  end

  def test_my_github_comment_with_a_parked_findings_exact_text_unparks_it
    result = sync(findings: [finding('body' => 'my text', 'parked' => true, 'parked_at' => 't0')], comments: [pending_comment])
    linked = result['docs']['findings/f1']

    assert_equal 'approved', linked['decision']
    refute linked.key?('parked')
    refute linked.key?('parked_at')
    assert_equal 'pending', result['docs']['gh/f1']['state']
    assert_includes result['plan']['problems'], 'f1: matches your comment on GitHub, so it is no longer parked'
  end

  def test_a_different_comment_on_a_parked_or_finalized_findings_line_is_imported_on_its_own
    [{ 'parked' => true }, { 'finalized' => true }].each do |flag|
      result = sync(findings: [finding(**flag)], comments: [pending_comment])

      assert_nil result['docs']['findings/f1']
      assert_equal %w[github my\ text], result['docs']['findings/gh-1'].values_at('source', 'body')
    end
  end

  def test_a_parked_finding_with_an_unpublished_repro_holds_nothing_back
    submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => 'Looks good', 'requested_at' => 't1' }
    result = sync(findings: [repro_finding('parked' => true)], repro: new_repro, submit:)

    assert_equal %w[submit_review], kinds(result)
    assert_empty @publisher.calls
    assert_empty result['plan']['problems']
  end

  def test_the_submit_names_the_parked_findings_but_its_hash_does_not
    submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => 'early round', 'requested_at' => 't1' }
    parked = sync(findings: [finding('parked' => true)], submit:)
    plain = sync(findings: [finding], submit:)

    assert_match(/^PUBLIC  submit_review COMMENT\n    early round\n    leaves out parked: f1$/, parked['report'])
    assert_equal plain['plan']['public_hash'], parked['plan']['public_hash']
  end

  def test_a_handled_submit_clears_the_summary_and_a_second_review_starts_fresh
    submit = { 'want' => 'submitted', 'event' => 'APPROVE', 'body' => 'LGTM', 'requested_at' => 't1' }
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
    findings = [finding('decision' => 'approved'), finding('id' => 'f2', 'decision' => 'approved', 'line' => 1, 'line_text' => 'a', 'parked' => true)]
    comments = [pending_comment('body' => 'claude text')]
    hash = sync(findings:, gh:, comments:, submit:)['plan']['public_hash']
    result = sync(findings:, gh:, comments:, submit:, apply: 'public', confirm: hash)

    assert_equal({ 'want' => 'none', 'event' => 'COMMENT', 'body' => '', 'requested_at' => 't1' }, result['docs']['review/submit'])

    again = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => 'second round', 'requested_at' => 't2' }
    findings[1] = findings[1].except('parked')
    second = sync(findings:, gh: { 'f1' => result['docs']['gh/f1'] }, comments: @github.comments, submit: again, snapshot: { 'last_submit_handled' => 't1' })

    assert_equal %w[add_to_review submit_review], kinds(second)
    assert_equal 'f2', second['plan']['actions'].first['finding']
    assert_nil second['docs']['review/submit']
  end

  def test_posting_alone_needs_the_matching_confirmation
    findings = [finding('decision' => 'post_now')]
    hash = sync(findings:)['plan']['public_hash']

    assert_raises(GenerateReviewArtifact::Sync::Refused) { sync(findings:, apply: 'public', confirm: 'wrong') }
    assert_empty @github.calls.select { it.first == 'rest' }

    result = sync(findings:, apply: 'public', confirm: hash)
    assert_equal 'posted', result['docs']['gh/f1']['state']
  end

  def test_submit_waits_for_private_actions_then_runs_once
    submit = { 'want' => 'submitted', 'event' => 'APPROVE', 'body' => 'LGTM', 'requested_at' => 't1' }
    findings = [finding('decision' => 'approved')]
    planned = sync(findings:, submit:)
    assert_equal %w[add_to_review submit_review], kinds(planned)
    assert_raises(GenerateReviewArtifact::Sync::Refused) { sync(findings:, submit:, apply: 'public', confirm: planned['plan']['public_hash']) }

    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
    comments = [pending_comment('body' => 'claude text')]
    hash = sync(findings:, gh:, comments:, submit:)['plan']['public_hash']
    result = sync(findings:, gh:, comments:, submit:, apply: 'public', confirm: hash)

    assert_includes @github.mutations, 'submitPullRequestReview'
    assert_empty kinds(result)
    assert_equal 'posted', result['docs']['gh/f1']['state']
    assert_equal 't1', result['docs']['github/snapshot']['last_submit_handled']
    assert_empty kinds(sync(findings:, gh:, comments:, submit:, snapshot: { 'last_submit_handled' => 't1' }))
  end

  def test_a_review_submitted_on_github_after_the_request_counts_as_the_submit
    submit = { 'want' => 'submitted', 'event' => 'APPROVE', 'body' => 'LGTM', 'requested_at' => '2026-10-27T15:16:42.205Z' }
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
    comments = [pending_comment('body' => 'claude text', 'state' => 'APPROVED', 'submitted_at' => '2026-10-27T15:31:24Z')]
    result = sync(findings: [finding('decision' => 'approved')], gh:, comments:, submit:)

    assert_empty kinds(result)
    assert_equal '2026-10-27T15:16:42.205Z', result['docs']['github/snapshot']['last_submit_handled']
  end

  def test_other_peoples_comments_are_imported_read_only
    other = pending_comment('state' => 'COMMENTED', 'author' => 'alex', 'body' => '**nit:** spacing', 'review' => 'R9')
    result = sync(findings: [], comments: [other])
    imported = result['docs']['findings/gh-1']

    assert_equal %w[github alex nitpick spacing], imported.values_at('source', 'author', 'label', 'subject')
    assert_empty kinds(result)
  end

  def their_comment = pending_comment('state' => 'COMMENTED', 'author' => 'alex', 'body' => '**nit:** spacing', 'review' => 'R9', 'created_at' => '2026-11-01T10:00:00Z')
  def imported(**overrides) = { 'id' => 'gh-1', 'source' => 'github', 'author' => 'alex', 'file' => 'app.rb', 'line' => 3, 'commit' => 'h1',
                                'decision' => 'open', 'body' => '**nit:** spacing', 'subject' => 'spacing' }.merge(overrides)
  def their_link = { 'gh-1' => { 'state' => 'posted', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => '**nit:** spacing', 'author' => 'alex' } }

  def test_a_thread_resolved_on_github_is_marked_resolved
    link = sync(findings: [], comments: [their_comment], resolved: ['PRRT_1'])['docs']['gh/gh-1']

    assert_equal [true, 'now'], link.values_at('resolved', 'resolved_at')
  end

  def test_a_thread_keeps_the_time_it_was_first_seen_resolved
    gh = { 'gh-1' => their_link['gh-1'].merge('resolved' => true, 'resolved_at' => 't0') }
    result = sync(findings: [imported], gh:, comments: [their_comment], resolved: ['PRRT_1'])

    assert_equal 't0', result['docs']['gh/gh-1']['resolved_at']
  end

  def test_a_comment_and_its_replies_carry_when_they_were_written
    reply = pending_comment('id' => 'N2', 'databaseId' => 2, 'state' => 'COMMENTED', 'author' => 'sam', 'body' => 'agreed', 'review' => 'R10',
                            'reply_to' => 1, 'created_at' => '2026-11-02T10:00:00Z')
    link = sync(findings: [], comments: [their_comment, reply])['docs']['gh/gh-1']

    assert_equal '2026-11-01T10:00:00Z', link['created_at']
    assert_equal [%w[sam 2026-11-02T10:00:00Z]], link['replies'].map { it.values_at('author', 'created_at') }
  end

  def test_a_resolve_on_the_page_never_touches_github
    result = sync(findings: [imported('resolved' => true, 'resolved_at' => 't0')], gh: their_link, comments: [their_comment], apply: 'private')

    assert_empty kinds(result)
    assert_empty @github.mutations
    assert_equal [false, nil], result['docs']['gh/gh-1'].values_at('resolved', 'resolved_at')
  end

  def test_a_deferred_comment_imports_its_tag_and_layer
    other = pending_comment('state' => 'COMMENTED', 'author' => 'alex', 'body' => '**issue (deferred to layer 3 (S2)):** hardcoded price', 'review' => 'R9')
    imported = sync(findings: [], comments: [other])['docs']['findings/gh-1']

    assert_equal ['issue', 'deferred', 'layer 3 (S2)', 'hardcoded price'], imported.values_at('label', 'tag', 'deferred_to', 'subject')
  end

  def test_a_pre_existing_comment_imports_its_tag
    other = pending_comment('state' => 'COMMENTED', 'author' => 'alex', 'body' => '**issue (pre-existing):** Already on main', 'review' => 'R9')
    imported = sync(findings: [], comments: [other])['docs']['findings/gh-1']

    assert_equal %w[issue pre-existing], imported.values_at('label', 'tag')
  end

  def test_a_local_term_in_a_comment_refuses_the_apply
    error = assert_raises(GenerateReviewArtifact::Sync::Refused) do
      sync(findings: [finding('decision' => 'approved', 'body' => 'run bin/internal-tool first')], apply: 'private', terms: ['bin/internal-tool'])
    end

    assert_match(/f1: contains 'bin\/internal-tool'/, error.message)
    assert_empty @github.mutations
  end

  def test_a_local_term_without_apply_is_reported_as_a_problem
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'run bin/internal-tool first')], terms: ['bin/internal-tool'])

    assert_includes result['plan']['problems'].join, "f1: contains 'bin/internal-tool'"
    assert_equal %w[add_to_review], kinds(result)
  end

  def test_a_local_term_the_pr_files_contain_is_allowed
    result = sync(findings: [finding('decision' => 'approved', 'body' => 'target needs a guard')], apply: 'private', terms: ['target'])

    assert_equal %w[addPullRequestReview addPullRequestReviewThread], @github.mutations
    assert_empty result['plan']['problems']
  end

  def on_github = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
  def assessment(**overrides) = { 'thread' => 'f1', 'verdict' => 'addressed', 'reply_body' => 'draft', 'round' => 2 }.merge(overrides)
  def my_reply(**overrides) = pending_comment(**{ 'id' => 'N2', 'databaseId' => 2, 'body' => 'draft', 'reply_to' => 1 }.merge(overrides))
  def reply_link(**overrides) = { 'state' => 'pending', 'comment_id' => 2, 'node_id' => 'N2', 'body_synced' => 'draft' }.merge(overrides)

  def reply_sync(assess: {}, gh_reply: {}, comments: [pending_comment], **rest)
    sync(findings: [finding('decision' => 'approved', 'body' => 'my text')], gh: on_github, assess:, gh_reply:, comments:, **rest)
  end

  def test_an_approved_reply_on_a_finding_with_a_github_comment_is_planned
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') })
    action = result['plan']['actions'].first

    assert_equal %w[add_reply], kinds(result)
    assert_equal ['r2-1', 'PRRT_1', 'draft'], action.values_at('assess', 'thread_id', 'body')
    assert_match(/reply in your review to s\n/, result['report'])
  end

  def test_a_linked_comment_records_its_review_thread
    assert_equal 'PRRT_1', reply_sync['docs']['gh/f1']['thread_id']
  end

  def test_an_approved_reply_goes_out_from_its_reply_body
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_body' => 'mine') })

    assert_equal 'mine', result['plan']['actions'].first['body']
  end

  def test_an_approved_reply_with_only_a_draft_reply_is_reported_and_not_planned
    [{ 'reply_body' => nil }, { 'reply_body' => '' }, { 'reply_body' => "  \n" }].each do |blank|
      result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'draft_reply' => 'old draft', **blank) })

      assert_empty kinds(result)
      assert_includes result['plan']['problems'], 'r2-1: the reply is empty; write it on the page'
    end
  end

  def test_an_approved_reply_with_no_reply_body_key_is_reported_and_not_planned
    result = reply_sync(assess: { 'r2-1' => { 'thread' => 'f1', 'verdict' => 'addressed', 'draft_reply' => 'old draft', 'round' => 2, 'reply_decision' => 'approved' } })

    assert_empty kinds(result)
    assert_includes result['plan']['problems'], 'r2-1: the reply is empty; write it on the page'
  end

  def test_an_open_reply_with_no_text_is_not_reported
    assert_empty reply_sync(assess: { 'r2-1' => assessment('reply_body' => nil) })['plan']['problems']
  end

  def test_an_open_reply_does_nothing
    assert_empty kinds(reply_sync(assess: { 'r2-1' => assessment }))
  end

  def test_a_reply_on_a_finding_not_on_github_is_a_problem
    result = sync(findings: [finding('decision' => 'approved')], assess: { 'r2-1' => assessment('reply_decision' => 'approved') })

    assert_equal %w[add_to_review], kinds(result)
    assert_match(/r2-1: its finding is not on GitHub yet/, result['plan']['problems'].first)
  end

  def test_a_reply_on_an_unknown_thread_is_a_problem
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, comments: [pending_comment('reply_to' => 77)])

    assert_empty kinds(result)
    assert_match(/r2-1:/, result['plan']['problems'].join)
  end

  def test_a_thread_node_id_is_used_directly
    result = reply_sync(assess: { 'r2-1' => assessment('thread' => 'PRRT_xyz', 'reply_decision' => 'approved') })

    assert_equal 'PRRT_xyz', result['plan']['actions'].first['thread_id']
    assert_match(/reply in your review to PRRT_xyz/, result['report'])
  end

  def test_apply_private_posts_the_reply_into_her_pending_review
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, apply: 'private')
    call = @github.calls.find { it.first == 'addPullRequestReviewThreadReply' }

    assert_equal %w[addPullRequestReviewThreadReply], @github.mutations
    assert_equal ['R1', 'PRRT_1', 'draft'], call.last.values_at(:review, :thread, :body)
    assert_empty kinds(result)
    assert_equal 'pending', result['docs']['gh_reply/r2-1']['state']
    assert_equal 901, result['docs']['gh_reply/r2-1']['comment_id']
    assert_empty result['plan']['problems']
  end

  def test_apply_private_starts_a_review_when_none_is_pending
    comments = [pending_comment('state' => 'COMMENTED', 'author' => 'alex')]
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, comments:, apply: 'private')

    assert_equal %w[addPullRequestReview addPullRequestReviewThreadReply], @github.mutations
    assert_equal 'R-new', @github.calls.find { it.first == 'addPullRequestReviewThreadReply' }.last[:review]
    assert_equal 'pending', result['docs']['gh_reply/r2-1']['state']
  end

  def test_an_edited_reply_body_updates_the_pending_reply
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_body' => 'better') },
                        gh_reply: { 'r2-1' => reply_link }, comments: [pending_comment, my_reply], apply: 'private')

    assert_equal %w[updatePullRequestReviewComment], @github.mutations
    assert_equal 'better', result['docs']['gh_reply/r2-1']['body_synced']
    assert_empty kinds(result)
  end

  def test_a_pending_reply_edited_to_blank_is_reported_and_not_updated
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_body' => '  ') },
                        gh_reply: { 'r2-1' => reply_link }, comments: [pending_comment, my_reply], apply: 'private')

    assert_empty @github.mutations
    assert_empty kinds(result)
    assert_includes result['plan']['problems'], 'r2-1: the reply is empty; write it on the page'
  end

  def test_an_unapproved_pending_reply_is_removed
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'dropped') },
                        gh_reply: { 'r2-1' => reply_link }, comments: [pending_comment, my_reply], apply: 'private')

    assert_equal %w[deletePullRequestReviewComment], @github.mutations
    assert_equal({ 'state' => 'none' }, result['docs']['gh_reply/r2-1'])
    assert_empty result['plan']['problems']
  end

  def test_a_reply_deleted_on_github_goes_back_to_open
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, gh_reply: { 'r2-1' => reply_link })

    assert_match(/r2-1: its reply is gone/, result['plan']['problems'].first)
    assert_equal 'open', result['docs']['assess/r2-1']['reply_decision']
    assert_equal({ 'state' => 'none' }, result['docs']['gh_reply/r2-1'])
    assert_empty kinds(result)
  end

  def test_a_reply_deleted_on_github_from_a_review_that_still_exists_is_dropped
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, gh_reply: { 'r2-1' => reply_link('review_id' => 'R1') }, empty_reviews: my_review)

    assert_equal 'r2-1: its reply is gone from your pending review; dropped', result['plan']['problems'].first
    assert_equal 'dropped', result['docs']['assess/r2-1']['reply_decision']
    assert_equal 'now', result['docs']['assess/r2-1']['deleted_on_github_at']
    assert_equal({ 'state' => 'none' }, result['docs']['gh_reply/r2-1'])
  end

  def test_a_reply_added_to_her_pending_review_is_not_finalized
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, apply: 'private')

    assert_nil result['docs']['assess/r2-1']&.dig('reply_finalized')
  end

  def test_a_finalized_reply_keeps_its_time_when_added
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_finalized' => true, 'reply_finalized_at' => 't0') }, apply: 'private')

    assert_nil result['docs']['assess/r2-1']
  end

  def test_an_unfinalized_reply_already_in_her_review_stays_unfinalized
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved') }, gh_reply: { 'r2-1' => reply_link }, comments: [pending_comment, my_reply])

    assert_nil result['docs']['assess/r2-1']
  end

  def test_a_discarded_review_unlocks_its_reply
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_finalized' => true, 'reply_finalized_at' => 't0') }, gh_reply: { 'r2-1' => reply_link })

    assert_equal [false, nil], result['docs']['assess/r2-1'].values_at('reply_finalized', 'reply_finalized_at')
  end

  def test_a_pending_reply_deleted_on_github_unlocks_it
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_finalized' => true, 'reply_finalized_at' => 't0') },
                        gh_reply: { 'r2-1' => reply_link('review_id' => 'R1') }, empty_reviews: my_review)

    assert_equal ['dropped', false, nil], result['docs']['assess/r2-1'].values_at('reply_decision', 'reply_finalized', 'reply_finalized_at')
  end

  def test_a_posted_reply_is_left_alone_and_not_counted_as_a_thread_reply
    comments = [pending_comment('state' => 'COMMENTED'), my_reply('state' => 'COMMENTED')]
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'dropped', 'reply_body' => 'changed') },
                        gh_reply: { 'r2-1' => reply_link('state' => 'posted') }, comments:)

    assert_empty kinds(result)
    assert_equal 'posted', result['docs']['gh_reply/r2-1']['state'] if result['docs']['gh_reply/r2-1']
    assert_empty result['docs']['gh/f1']['replies']
    refute(result['docs'].keys.any? { it.start_with?('findings/gh-') })
  end

  def test_a_local_term_in_a_reply_refuses_the_apply
    error = assert_raises(GenerateReviewArtifact::Sync::Refused) do
      reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_body' => 'run bin/internal-tool first') }, apply: 'private', terms: ['bin/internal-tool'])
    end

    assert_match(/r2-1: contains 'bin\/internal-tool'/, error.message)
    assert_empty @github.mutations
  end

  def test_a_local_term_in_an_updated_reply_is_reported
    result = reply_sync(assess: { 'r2-1' => assessment('reply_decision' => 'approved', 'reply_body' => 'run bin/internal-tool first') },
                        gh_reply: { 'r2-1' => reply_link }, comments: [pending_comment, my_reply], terms: ['bin/internal-tool'])

    assert_equal %w[update_reply], kinds(result)
    assert_includes result['plan']['problems'].join, "r2-1: contains 'bin/internal-tool'"
  end

  def test_public_apply_never_runs_reply_actions
    findings = [finding('decision' => 'post_now')]
    assess = { 'r2-1' => assessment('thread' => 'PRRT_xyz', 'reply_decision' => 'approved') }
    planned = sync(findings:, assess:)
    assert_equal %w[post_single add_reply], kinds(planned)
    assert_raises(GenerateReviewArtifact::Sync::Refused) { sync(findings:, assess:, apply: 'public', confirm: planned['plan']['public_hash']) }
    assert_empty @github.mutations

    result = sync(findings: [finding('decision' => 'approved', 'body' => 'my text')], gh: on_github, assess:, comments: [pending_comment],
                  submit: { 'want' => 'submitted', 'requested_at' => 't1' }, apply: 'private')
    assert_equal %w[addPullRequestReviewThreadReply], @github.mutations
    assert_equal %w[submit_review], kinds(result)
  end

  def their_issue_comment = { 'databaseId' => 11, 'author' => 'alex', 'body' => 'The QA steps skip the cart', 'created_at' => 't1' }
  def top_reply(**overrides) = { 'comment' => 'issue-11', 'reply_body' => 'Added a cart step', 'reply_decision' => 'approved' }.merge(overrides)

  def test_human_top_level_comments_and_review_bodies_reach_the_snapshot_and_bots_do_not
    issue_comments = [their_issue_comment, { 'databaseId' => 12, 'author' => 'coderabbitai', 'bot' => true, 'body' => 'Walkthrough' },
                      { 'databaseId' => 13, 'author' => 'ci[bot]', 'body' => 'Deployed' }]
    empty_reviews = [{ 'id' => 'R5', 'databaseId' => 55, 'state' => 'COMMENTED', 'author' => 'sam', 'body' => 'Fine overall', 'submitted_at' => 't2' },
                     { 'id' => 'R6', 'databaseId' => 56, 'state' => 'APPROVED', 'author' => 'sam', 'body' => '' },
                     { 'id' => 'R7', 'databaseId' => 57, 'state' => 'COMMENTED', 'author' => 'copilot', 'bot' => true, 'body' => 'Overview' }]

    comments = sync(findings: [], issue_comments:, empty_reviews:)['docs']['github/snapshot']['comments']

    assert_equal [{ 'key' => 'issue-11', 'author' => 'alex', 'body' => 'The QA steps skip the cart', 'url' => 'iurl11', 'created_at' => 't1' },
                  { 'key' => 'review-55', 'author' => 'sam', 'body' => 'Fine overall', 'url' => 'rurl55', 'created_at' => 't2' }], comments
  end

  def test_an_approved_top_level_reply_is_a_public_post_comment
    result = sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply })

    assert_equal %w[post_comment], kinds(result)
    assert_equal ['reply-issue-11-1', 'Added a cart step'], result['plan']['actions'].first.values_at('assess', 'body')
    assert_empty result['plan']['problems']
    assert_match(/PUBLIC  post a top-level comment on the pull request, replying to @alex\n    Added a cart step/, result['report'])
    refute_nil result['plan']['public_hash']
  end

  def test_an_open_or_empty_top_level_reply_posts_nothing
    assert_empty kinds(sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply('reply_decision' => 'open') }))

    result = sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply('reply_body' => ' ') })
    assert_empty kinds(result)
    assert_includes result['plan']['problems'], 'reply-issue-11-1: the reply is empty; write it on the page'
  end

  def test_apply_private_leaves_a_top_level_reply_alone
    result = sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply }, apply: 'private')

    assert_empty @github.mutations
    assert_equal %w[post_comment], kinds(result)
  end

  def test_apply_public_posts_the_top_level_reply_and_links_it
    args = { findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply } }
    hash = sync(**args)['plan']['public_hash']

    result = sync(**args, apply: 'public', confirm: hash)

    assert_equal [['POST', 'issues/7/comments']], @github.requests.select { it.first == 'POST' }
    assert_equal({ body: 'Added a cart step' }, @github.calls.find { it.first == 'rest' }.last)
    assert_empty kinds(result)
    assert_equal ['posted', 901, 'iurl901'], result['docs']['gh_reply/reply-issue-11-1'].values_at('state', 'comment_id', 'url')
  end

  def test_an_empty_comment_review_is_never_submitted_and_is_handled_once_the_replies_post
    submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => ' ', 'requested_at' => 't1' }
    args = { findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply }, submit: }
    planned = sync(**args)

    assert_equal %w[post_comment], kinds(planned)
    assert_nil planned['docs']['review/submit']

    result = sync(**args, apply: 'public', confirm: planned['plan']['public_hash'])

    refute_includes @github.mutations, 'addPullRequestReview'
    assert_equal 'posted', result['docs']['gh_reply/reply-issue-11-1']['state']
    assert_equal 't1', result['docs']['github/snapshot']['last_submit_handled']
    assert_equal 'none', result['docs']['review/submit']['want']
  end

  def test_an_approval_or_a_summary_with_only_top_level_replies_is_still_submitted
    [{ 'event' => 'APPROVE', 'body' => '' }, { 'event' => 'COMMENT', 'body' => 'Thanks all' }].each do |review|
      submit = { 'want' => 'submitted', 'requested_at' => 't1' }.merge(review)
      result = sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply }, submit:)

      assert_equal %w[post_comment submit_review], kinds(result)
    end
  end

  def test_a_posted_top_level_reply_stays_posted_and_a_deleted_one_reopens
    mine = { 'databaseId' => 20, 'author' => 'viewer', 'body' => 'Added a cart step' }
    link = { 'state' => 'posted', 'comment_id' => 20, 'body_synced' => 'Added a cart step' }

    kept = sync(findings: [], issue_comments: [their_issue_comment, mine], assess: { 'reply-issue-11-1' => top_reply }, gh_reply: { 'reply-issue-11-1' => link })
    assert_empty kinds(kept)
    assert_empty kept['plan']['problems']

    gone = sync(findings: [], issue_comments: [their_issue_comment], assess: { 'reply-issue-11-1' => top_reply }, gh_reply: { 'reply-issue-11-1' => link })
    assert_equal 'open', gone['docs']['assess/reply-issue-11-1']['reply_decision']
    assert_equal({ 'state' => 'none' }, gone['docs']['gh_reply/reply-issue-11-1'])
  end

  def self.repro_record
    { 'finding' => 'f1', 'subject' => FakePublisher::C, 'spec_paths' => ['spec/x_spec.rb'], 'spec_text' => "it {}\n", 'verdict' => 'reproduced',
      'expect' => { 'subject' => 'fail' }, 'runs' => { 'subject' => { 'commit' => FakePublisher::C, 'status' => 'failed' }, 'x' => { 'status' => 'failed' } } }
  end

  def spec_body = "claude text\n\n#{repro_block('it {}')}"
  def repro_finding(**overrides) = finding('decision' => 'approved', 'body' => spec_body, 'reproduction_steps' => STEPS, **overrides)
  def new_repro = { 'f1' => SyncTest.repro_record }

  def test_a_spec_block_with_a_new_repro_plans_a_publish_and_holds_the_comment
    result = sync(findings: [repro_finding], repro: new_repro)
    action = result['plan']['actions'].first

    assert_equal %w[publish_repro], kinds(result)
    assert_equal ['alice/repro/7/f1-1', FakePublisher::P, FakePublisher::C, %w[spec/x_spec.rb repro-runs/subject.md]],
                 action.values_at('branch', 'sha', 'parent', 'files')
    assert_equal "Show the total is off\n\nRan subject.\n", action['message']
    assert_equal [[:preview, 7, 'f1']], @publisher.calls
    assert_match(/^PUBLIC  publish_repro f1: push pppppppppp \(on cccccccccc\) to the new branch alice\/repro\/7\/f1-1$/, result['report'])
    assert_match(/^      Reproduced by Show the total is off$/, result['report'])
    refute_nil result['plan']['public_hash']
  end

  def test_a_removal_repro_plans_a_publish_that_names_the_removal_commit_and_links_it_in_the_block
    @publisher = FakePublisher.new.tap { it.removal = true }
    result = sync(findings: [repro_finding], repro: new_repro)
    action = result['plan']['actions'].first

    assert_equal 'Remove the rounding', action.dig('removal', 'title')
    assert_includes result['report'], "the removal commit rrrrrrrrrr \"Remove the rounding\" goes beneath it"
    assert_includes action['block'], "Tried without the code by Show the total is fine\n"
    assert_includes action['block'], "What was removed: [Remove the rounding](https://github.com/acme/shop/commit/#{'r' * 40})"
    assert_includes action['block'], '- [affected commit, code removed `cccccccccc`: passed]'
    assert_includes action['block'], '- [affected commit, as it is `cccccccccc`: failed]'
  end

  def test_a_removal_repro_published_already_links_the_removal_commit_again
    entry = { 'sha' => FakePublisher::P, 'branch' => 'alice/repro/7/f1-1', 'subject' => FakePublisher::C, 'title' => 'Show the total is fine',
              'files' => %w[spec/x_spec.rb repro-runs/subject.md], 'removal' => { 'sha' => 'r' * 40, 'title' => 'Remove the rounding' } }
    record = SyncTest.repro_record.merge('published' => [entry], 'mode_kind' => 'removal')
    body = sync(findings: [repro_finding], repro: { 'f1' => record })['docs']['findings/f1']['body']

    assert_includes body, "What was removed: [Remove the rounding](https://github.com/acme/shop/commit/#{'r' * 40})"
    assert_includes body, 'Tried without the code by'
  end

  def test_an_old_repro_record_keeps_the_inline_spec_and_never_calls_the_publisher
    result = sync(findings: [repro_finding], repro: { 'f1' => SyncTest.repro_record.except('subject') })

    assert_equal %w[add_to_review], kinds(result)
    assert_equal spec_body, result['plan']['actions'].first['body']
    assert_empty @publisher.calls
  end

  def test_an_open_finding_is_not_previewed
    result = sync(findings: [repro_finding('decision' => 'open')], repro: new_repro)

    assert_empty kinds(result)
    assert_empty @publisher.calls
  end

  def test_a_preview_refusal_holds_the_comment_with_the_reason
    @publisher = FakePublisher.new.tap { it.preview_error = 'spec/x_spec.rb: bin/internal-tool; publish checks failed' }
    result = sync(findings: [repro_finding], repro: new_repro)

    assert_empty kinds(result)
    assert_equal ['f1: its repro cannot be published, so its comment is held: spec/x_spec.rb: bin/internal-tool; publish checks failed'], result['plan']['problems']
  end

  def test_without_a_publisher_a_new_repro_is_a_problem_and_its_comment_is_held
    result = sync(findings: [repro_finding], repro: new_repro, publisher: nil)

    assert_empty kinds(result)
    assert_equal ['f1: its repro cannot be published, so its comment is held: repro publishing is not configured'], result['plan']['problems']
  end

  def test_applying_the_publish_rewrites_the_block_and_then_plans_the_comment
    hash = sync(findings: [repro_finding], repro: new_repro)['plan']['public_hash']
    result = sync(findings: [repro_finding], repro: new_repro, apply: 'public', confirm: hash)
    body = result['docs']['findings/f1']['body']

    assert_equal [:publish, 7, 'f1', FakePublisher::P], @publisher.calls.find { it.first == :publish }
    assert_empty @github.mutations
    assert_equal "claude text\n\n<!-- repro:start f1 -->\nReproduced by Show the total is off\n\n" \
                 "- [affected commit `cccccccccc`: failed](https://github.com/acme/shop/blob/#{FakePublisher::P}/repro-runs/subject.md?plain=1)\n<!-- repro:end f1 -->", body
    assert_equal %w[add_to_review], kinds(result)
    assert_equal body, result['plan']['actions'].first['body']
    refute result['docs'].key?('repro/f1')
    written = result['docs']['reproduction/f1-runner']
    assert_equal %w[f1 runner], written.values_at('finding', 'name')
    assert_equal FakePublisher::P, written.dig('runner', 'published').last['sha']
    assert_equal %w[subject], written.dig('runner', 'run_files').keys
  end

  def test_publishing_a_runner_reproduction_writes_back_to_its_doc_and_keeps_its_fix_results
    reproduction = GenerateReviewArtifact::Reproduction
    doc = reproduction.runner_doc('f1', SyncTest.repro_record, repo: 'acme/shop', at: 'then').merge('fix' => { 'e' * 40 => { 'result' => 'fixed' } })
    given = { repro: reproduction.runner_records([doc]), reproductions: { 'f1' => [doc] }, runner_docs: { 'f1' => doc } }
    hash = sync(findings: [repro_finding], **given)['plan']['public_hash']
    docs = sync(findings: [repro_finding], **given, apply: 'public', confirm: hash)['docs']

    refute docs.key?('repro/f1')
    written = docs['reproduction/f1-runner']
    assert_equal [FakePublisher::P, 'then', { 'e' * 40 => { 'result' => 'fixed' } }], [written.dig('runner', 'published').last['sha'], written['at'], written['fix']]
  end

  def test_a_repro_published_already_swaps_the_spec_for_its_links_and_is_not_published_again
    entry = { 'sha' => FakePublisher::P, 'branch' => 'alice/repro/7/f1-1', 'subject' => FakePublisher::C, 'title' => 'Show the total is off',
              'files' => %w[spec/x_spec.rb repro-runs/subject.md] }
    result = sync(findings: [repro_finding], repro: { 'f1' => SyncTest.repro_record.merge('published' => [entry]) })
    body = result['docs']['findings/f1']['body']

    assert_equal "claude text\n\n<!-- repro:start f1 -->\nReproduced by Show the total is off\n\n" \
                 "- [affected commit `cccccccccc`: failed](https://github.com/acme/shop/blob/#{FakePublisher::P}/repro-runs/subject.md)\n<!-- repro:end f1 -->", body
    assert_equal %w[add_to_review], kinds(result)
    assert_equal body, result['plan']['actions'].first['body']
    assert_empty @publisher.calls
    assert_nil result['plan']['public_hash']
  end

  def published_entry = { 'sha' => FakePublisher::P, 'branch' => 'alice/repro/7/f1-1', 'subject' => FakePublisher::C, 'title' => 'Show the total is off',
                          'files' => %w[spec/x_spec.rb repro-runs/subject.md] }

  def old_block(extra = '') = "claude text\n\n<!-- repro:start f1 -->\nReproduced by [Show the total is off](https://github.com/acme/shop/commit/#{FakePublisher::P})\n#{extra}<!-- repro:end f1 -->"

  def current_block = "claude text\n\n<!-- repro:start f1 -->\nReproduced by Show the total is off\n\n" \
                      "- [affected commit `cccccccccc`: failed](https://github.com/acme/shop/blob/#{FakePublisher::P}/repro-runs/subject.md)\n<!-- repro:end f1 -->"

  def test_a_published_repro_block_in_an_older_format_is_rebuilt_from_its_record
    result = sync(findings: [repro_finding('body' => old_block)], repro: { 'f1' => SyncTest.repro_record.merge('published' => [published_entry]) })

    assert_equal current_block, result['docs']['findings/f1']['body']
    assert_equal current_block, result['plan']['actions'].first['body']
    assert_empty @publisher.calls
  end

  def test_a_published_repro_block_already_current_is_not_rewritten
    result = sync(findings: [repro_finding('body' => current_block)], repro: { 'f1' => SyncTest.repro_record.merge('published' => [published_entry]) })

    assert_nil result['docs']['findings/f1']
  end

  def test_a_repro_block_with_lines_the_reviewer_wrote_is_left_alone
    body = old_block("Also seen on the review app.\n")
    result = sync(findings: [repro_finding('body' => body)], repro: { 'f1' => SyncTest.repro_record.merge('published' => [published_entry]) })

    assert_equal body, result['plan']['actions'].first['body']
  end

  def test_the_repro_block_of_a_posted_comment_is_left_alone
    gh = { 'f1' => { 'state' => 'posted', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => old_block } }
    comments = [pending_comment('body' => old_block, 'state' => 'SUBMITTED')]
    result = sync(findings: [repro_finding('body' => old_block)], gh:, comments:, repro: { 'f1' => SyncTest.repro_record.merge('published' => [published_entry]) })

    refute_equal current_block, result['docs'].dig('findings/f1', 'body')
    assert_empty result['plan']['actions']
  end

  def test_a_repro_published_on_another_subject_is_published_again
    entry = { 'sha' => 'o' * 40, 'branch' => 'alice/repro/7/f1-1', 'subject' => 'd' * 40, 'files' => %w[spec/x_spec.rb] }
    result = sync(findings: [repro_finding], repro: { 'f1' => SyncTest.repro_record.merge('published' => [entry]) })

    assert_equal %w[publish_repro], kinds(result)
  end

  def test_a_failed_publish_keeps_the_spec_block_and_holds_the_comment
    hash = sync(findings: [repro_finding], repro: new_repro)['plan']['public_hash']
    @publisher.publish_error = 'push of p to refs/heads/x failed'
    result = sync(findings: [repro_finding], repro: new_repro, apply: 'public', confirm: hash)

    assert_nil result['docs']['findings/f1']
    assert_nil result['docs']['reproduction/f1-runner']
    assert_includes result['plan']['problems'], 'f1: publishing its repro failed, so its comment stays held: push of p to refs/heads/x failed'
  end

  def test_the_review_is_not_submitted_while_a_repro_is_unpublished
    submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => '', 'requested_at' => 't1' }
    result = sync(findings: [repro_finding], repro: new_repro, submit:)

    assert_equal %w[publish_repro], kinds(result)
    assert(result['plan']['problems'].any? { it.start_with?('the review is not submitted while a repro is unpublished') })
  end

  def test_an_approved_finding_with_a_blank_comment_posts_nothing_and_publishes_nothing
    submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => '', 'requested_at' => 't1' }
    result = sync(findings: [finding('decision' => 'approved', 'body' => " \n", 'claude_body' => nil, 'reproduction_steps' => STEPS)], repro: new_repro, submit:)

    assert_empty kinds(result)
    assert_includes result['plan']['problems'], 'f1: the comment is empty; write it on the page'
    assert_includes result['plan']['problems'], 'the review is not submitted while f1 has no written comment: write it on the page or take it out, then sync again'
    refute(result['plan']['problems'].any? { it.include?('a repro is unpublished') })
  end

  def test_a_comment_holding_only_a_repro_block_is_not_written
    result = sync(findings: [repro_finding('body' => repro_block('it {}'), 'decision' => 'post_now')], repro: new_repro)

    assert_empty kinds(result)
    assert_includes result['plan']['problems'], 'f1: the comment is empty; write it on the page'
  end

  def test_a_pending_comment_emptied_on_the_page_is_not_pushed
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'my text' } }
    result = sync(findings: [finding('decision' => 'approved', 'body' => '')], gh:, comments: [pending_comment], apply: 'private')

    assert_empty @github.mutations
    assert_includes result['plan']['problems'], 'f1: the comment is empty; write it on the page'
  end

  def bare_finding(**overrides) = finding('decision' => 'approved', 'reproduction_steps' => STEPS, **overrides)
  def removal_record(sensitivity) = SyncTest.repro_record.merge('mode_kind' => 'removal', 'sensitivity' => sensitivity)

  def test_an_approved_reproduced_finding_without_a_block_gets_the_publish_on_by_default
    result = sync(findings: [bare_finding], repro: new_repro)

    assert_equal %w[publish_repro], kinds(result)
    assert_equal spec_body, result['docs']['findings/f1']['body']
    assert_equal [[:preview, 7, 'f1']], @publisher.calls
  end

  def test_a_default_on_finding_with_a_pending_comment_updates_it_once_published
    gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
    comments = [pending_comment('body' => 'claude text')]
    result = sync(findings: [bare_finding], repro: new_repro, gh:, comments:)

    assert_equal %w[publish_repro], kinds(result)
    assert_equal spec_body, result['docs']['findings/f1']['body']
  end

  def test_a_finding_with_the_publish_unticked_stays_off
    result = sync(findings: [bare_finding('repro_include' => false)], repro: new_repro)

    assert_equal %w[add_to_review], kinds(result)
    assert_equal 'claude text', result['plan']['actions'].first['body']
    assert_empty @publisher.calls
  end

  def test_without_a_publisher_the_default_is_off_and_nothing_is_held
    result = sync(findings: [bare_finding], repro: new_repro, publisher: nil)

    assert_equal %w[add_to_review], kinds(result)
    assert_empty result['plan']['problems']
    assert_equal 'claude text', result['plan']['actions'].first['body']
  end

  def test_a_finding_already_posted_is_left_alone
    gh = { 'f1' => { 'state' => 'posted', 'comment_id' => 1, 'body_synced' => 'claude text' } }
    result = sync(findings: [bare_finding], repro: new_repro, gh:, comments: [pending_comment('state' => 'posted', 'body' => 'claude text')])

    assert_empty kinds(result)
    assert_empty @publisher.calls
    assert_nil result['docs']['findings/f1']
  end

  def test_an_open_finding_without_a_block_is_not_defaulted_on
    result = sync(findings: [bare_finding('decision' => 'open')], repro: new_repro)

    assert_empty kinds(result)
    assert_nil result['docs']['findings/f1']
    assert_empty @publisher.calls
  end

  def test_a_removal_repro_shown_to_be_sensitive_is_on_by_default
    @publisher = FakePublisher.new.tap { it.removal = true }
    result = sync(findings: [bare_finding], repro: { 'f1' => removal_record('shown') })

    assert_equal %w[publish_repro], kinds(result)
  end

  def test_a_removal_repro_not_shown_to_be_sensitive_stays_off
    [removal_record('none'), removal_record('inconclusive'), SyncTest.repro_record.merge('mode_kind' => 'removal')].each do |record|
      result = sync(findings: [bare_finding], repro: { 'f1' => record })

      assert_equal %w[add_to_review], kinds(result)
      assert_empty @publisher.calls
    end
  end

  def test_a_repro_that_did_not_reproduce_stays_off
    result = sync(findings: [bare_finding], repro: { 'f1' => SyncTest.repro_record.merge('verdict' => 'not_reproduced') })

    assert_equal %w[add_to_review], kinds(result)
    assert_empty @publisher.calls
  end

  def test_a_default_on_repro_published_already_gets_its_links_without_a_new_publish
    entry = { 'sha' => FakePublisher::P, 'branch' => 'alice/repro/7/f1-1', 'subject' => FakePublisher::C, 'title' => 'Show the total is off',
              'files' => %w[spec/x_spec.rb repro-runs/subject.md] }
    result = sync(findings: [bare_finding], repro: { 'f1' => SyncTest.repro_record.merge('published' => [entry]) })
    body = result['docs']['findings/f1']['body']

    assert_equal %w[add_to_review], kinds(result)
    assert_includes body, "Reproduced by Show the total is off\n"
    refute_includes body, 'Reproduction'
    assert_empty @publisher.calls
  end

  def test_applying_a_default_on_publish_leaves_the_links_in_the_body_and_does_not_default_on_again
    hash = sync(findings: [bare_finding], repro: new_repro)['plan']['public_hash']
    result = sync(findings: [bare_finding], repro: new_repro, apply: 'public', confirm: hash)

    assert_equal %w[add_to_review], kinds(result)
    assert_includes result['docs']['findings/f1']['body'], 'Reproduced by Show the total is off'
    assert_equal 1, @publisher.calls.count { it.first == :publish }
  end

  def test_a_block_that_already_links_its_commit_is_left_alone
    linked = "claude text\n\n<!-- repro:start f1 -->\nReproduced by [x](https://github.com/acme/shop/commit/#{FakePublisher::P})\n<!-- repro:end f1 -->"
    result = sync(findings: [repro_finding('body' => linked)], repro: new_repro)

    assert_equal %w[add_to_review], kinds(result)
    assert_empty @publisher.calls
  end

  def claim(**overrides) = finding('decision' => 'approved', 'behavior_claim' => true, **overrides)
  def claim_submit = { 'want' => 'submitted', 'event' => 'COMMENT', 'body' => '', 'requested_at' => 't1' }
  def claim_gh = { 'f1' => { 'state' => 'pending', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
  def claim_comments = [pending_comment('body' => 'claude text')]
  def incomplete_line = 'f1: claims behaviour: add reproduction steps or a reproduction that runs; sync --apply public refuses it unless --allow-unproven names it'
  def refused_line = 'f1: claims behaviour: add reproduction steps or a reproduction that runs'

  def test_an_approved_claim_without_proof_is_previewed_as_a_problem_and_still_joins_the_review
    result = sync(findings: [claim], publisher: nil)

    assert_equal %w[add_to_review], kinds(result)
    assert_equal [incomplete_line], result['plan']['problems']

    applied = sync(findings: [claim], apply: 'private', publisher: nil)
    assert_includes @github.mutations, 'addPullRequestReviewThread'
    assert_equal 'pending', applied['docs']['gh/f1']['state']
  end

  def test_public_apply_refuses_a_submit_that_would_publish_an_unproven_claim
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil)['plan']['public_hash']
    error = assert_raises(GenerateReviewArtifact::Sync::Refused) do
      sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: hash, publisher: nil)
    end

    assert_includes error.message, "not posting:\n#{refused_line}\n"
    refute_includes @github.mutations, 'submitPullRequestReview'
  end

  def test_public_apply_submits_a_claim_with_a_reproduction_that_ran
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, reproductions: claim_reproductions, publisher: nil)['plan']['public_hash']
    sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, reproductions: claim_reproductions, apply: 'public', confirm: hash, publisher: nil)

    assert_includes @github.mutations, 'submitPullRequestReview'
  end

  def test_a_walk_transcript_never_reaches_github
    transcript = "$ curl https://shop-pr-7.internal.example/api/states\nHTTP/1.1 400 Bad Request"
    walked = { 'f1' => [{ 'finding' => 'f1', 'name' => 'walk', 'verdict' => 'reproduced', 'runs' => [{ 'label' => 'review app', 'result' => 'fail', 'log' => transcript }] }] }
    planned = sync(findings: [claim], reproductions: walked, publisher: nil)
    sync(findings: [claim], reproductions: walked, apply: 'private', publisher: nil)
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, reproductions: walked, publisher: nil)['plan']['public_hash']
    sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, reproductions: walked, apply: 'public', confirm: hash, publisher: nil)

    assert_equal %w[add_to_review], kinds(planned)
    assert_includes @github.mutations, 'submitPullRequestReview'
    refute_includes JSON.generate([planned['plan'], @github.calls, @github.requests]), 'internal.example'
  end

  def claim_reproductions = { 'f1' => [{ 'finding' => 'f1', 'name' => 'script', 'verdict' => 'not_reproduced', 'runs' => [{ 'label' => 'head', 'result' => 'pass' }] }] }

  def test_with_the_rule_off_an_unproven_claim_posts_and_no_problem_names_it
    first = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil, rule: false)
    sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: first['plan']['public_hash'], publisher: nil, rule: false)

    assert_includes @github.mutations, 'submitPullRequestReview'
    refute(first['plan']['problems'].any? { it.start_with?('f1:') })
  end

  def test_with_the_rule_off_an_allow_list_is_refused
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil, rule: false)['plan']['public_hash']
    error = assert_raises(GenerateReviewArtifact::Sync::Refused) do
      sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: hash, allow_unproven: ['f1'], publisher: nil, rule: false)
    end

    assert_includes error.message, '(none)'
  end

  def test_public_apply_submits_an_unproven_claim_the_reviewer_allowed
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil)['plan']['public_hash']
    sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: hash, allow_unproven: ['f1'], publisher: nil)

    assert_includes @github.mutations, 'submitPullRequestReview'
  end

  def test_public_apply_refuses_an_allow_list_that_is_not_the_unproven_set
    hash = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil)['plan']['public_hash']
    { %w[f1 f9] => 'extra f9', %w[f9] => 'missing f1; extra f9' }.each do |allowed, difference|
      error = assert_raises(GenerateReviewArtifact::Sync::Refused) do
        sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: hash, allow_unproven: allowed, publisher: nil)
      end

      assert_includes error.message, difference
      refute_includes @github.mutations, 'submitPullRequestReview'
    end
  end

  def test_public_apply_submits_once_the_claim_has_reproduction_steps
    findings = [claim('reproduction_steps' => STEPS)]
    result = sync(findings:, gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil)
    assert_empty result['plan']['problems']

    sync(findings:, gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: result['plan']['public_hash'], publisher: nil)
    assert_includes @github.mutations, 'submitPullRequestReview'
  end

  def test_public_apply_submits_once_the_claim_has_a_repro_that_ran
    ran = SyncTest.repro_record.merge('verdict' => 'not_reproduced')
    result = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, repro: { 'f1' => ran }, publisher: nil)
    assert_empty result['plan']['problems']

    sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, repro: { 'f1' => ran }, apply: 'public', confirm: result['plan']['public_hash'], publisher: nil)
    assert_includes @github.mutations, 'submitPullRequestReview'
  end

  def test_a_skipped_repro_does_not_count_as_proof
    skipped = { 'verdict' => 'not_attempted', 'reason' => 'needs a browser' }
    result = sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, repro: { 'f1' => skipped }, publisher: nil)

    assert_match(/the repro was skipped: needs a browser/, result['plan']['problems'].first)
    assert_raises(GenerateReviewArtifact::Sync::Refused) do
      sync(findings: [claim], gh: claim_gh, comments: claim_comments, submit: claim_submit, repro: { 'f1' => skipped }, apply: 'public', confirm: result['plan']['public_hash'], publisher: nil)
    end
  end

  def test_posting_an_unproven_claim_alone_is_refused
    findings = [claim('decision' => 'post_now')]
    hash = sync(findings:, publisher: nil)['plan']['public_hash']

    error = assert_raises(GenerateReviewArtifact::Sync::Refused) { sync(findings:, apply: 'public', confirm: hash, publisher: nil) }
    assert_includes error.message, refused_line
    assert_empty @github.calls.select { it.first == 'rest' }

    proven = [claim('decision' => 'post_now', 'reproduction_steps' => 'open the cart')]
    sync(findings: proven, apply: 'public', confirm: sync(findings: proven, publisher: nil)['plan']['public_hash'], publisher: nil)
    assert(@github.calls.any? { it.first == 'rest' })
  end

  def test_other_findings_never_block_the_public_apply
    [claim('source' => 'github'), finding('decision' => 'post_now'), claim('decision' => 'post_now', 'behavior_claim' => false), claim('decision' => 'dropped')].each do |f|
      f = f.merge('decision' => 'post_now') if f['source'] == 'github'
      result = sync(findings: [f], publisher: nil)
      assert_empty result['plan']['problems']
    end

    findings = [claim('behavior_claim' => false)]
    result = sync(findings:, gh: claim_gh, comments: claim_comments, submit: claim_submit, publisher: nil)
    sync(findings:, gh: claim_gh, comments: claim_comments, submit: claim_submit, apply: 'public', confirm: result['plan']['public_hash'], publisher: nil)
    assert_includes @github.mutations, 'submitPullRequestReview'
  end

  def spec_only = { 'f1' => { 'verdict' => 'reproduced' } }
  def steps_line(url = "#{APP}/") = "f1: #{GenerateReviewArtifact::Evidence::SPEC_ONLY} #{url}"

  def test_a_reproduced_finding_without_manual_steps_is_reported_and_never_blocks_the_public_apply
    findings = [finding('decision' => 'post_now')]
    result = sync(findings:, repro: spec_only, publisher: nil)

    assert_equal [steps_line], result['plan']['problems']
    assert_includes result['report'], "problem: #{steps_line}"

    sync(findings:, repro: spec_only, apply: 'public', confirm: result['plan']['public_hash'], publisher: nil)
    assert(@github.calls.any? { it.first == 'rest' })
  end

  def test_steps_that_do_not_link_the_review_app_are_reported
    result = sync(findings: [finding('reproduction_steps' => '1. Open the configurator')], publisher: nil)

    assert_equal ["f1: #{GenerateReviewArtifact::Evidence::NOT_LINKED} #{APP}/"], result['plan']['problems']
  end

  def test_the_steps_report_names_why_there_is_no_review_app
    none = { 'url' => nil, 'sha' => 'h1', 'checked' => true, 'reason' => 'GitHub records no deployment for this PR' }
    result = sync(findings: [finding], repro: spec_only, review_app: none, publisher: nil)

    assert_equal ["f1: #{GenerateReviewArtifact::Evidence::SPEC_ONLY} (none found: GitHub records no deployment for this PR; say so in the steps)"], result['plan']['problems']
  end

  def test_a_posted_finding_is_not_reported_for_its_steps
    posted = { 'f1' => { 'state' => 'posted', 'comment_id' => 1, 'node_id' => 'N1', 'body_synced' => 'claude text' } }
    result = sync(findings: [finding], repro: spec_only, gh: posted, comments: [pending_comment('state' => 'COMMENTED', 'body' => 'claude text')], publisher: nil)

    assert_empty result['plan']['problems']
  end
  REMOVED_PATCH = "@@ -1,4 +1,3 @@\n a\n-gone\n b\n c".freeze
  AFTER_REMOVAL = "a\nb\nc\n".freeze

  def removed(**overrides) = finding('decision' => 'approved', 'side' => 'LEFT', 'line' => 2, 'line_text' => 'gone', **overrides)

  def removed_sync(findings: [removed], **options) = sync(findings:, patch: REMOVED_PATCH, texts: { 'app.rb' => AFTER_REMOVAL }, **options)

  def test_a_finding_on_a_removed_line_is_posted_on_the_left_side
    action = removed_sync['plan']['actions'].first

    assert_equal ['add_to_review', 'LINE', 'LEFT', 2], action.values_at('kind', 'subject_type', 'side', 'line')
  end

  def test_the_left_side_reaches_github_when_it_joins_the_pending_review
    removed_sync(apply: 'private')

    assert_equal 'LEFT', @github.comments.last['side']
  end

  def test_a_new_file_finding_still_carries_no_side
    refute_includes sync(findings: [finding('decision' => 'approved')])['plan']['actions'].first, 'side'
  end

  def test_the_base_line_is_found_by_its_text_when_the_commit_numbered_it_differently
    action = removed_sync(findings: [removed('line' => 9)])['plan']['actions'].first

    assert_equal 2, action['line']
  end

  def test_identical_removed_lines_with_a_wrong_number_are_a_problem_not_a_guess
    patch = "@@ -1,5 +1,3 @@\n a\n-gone\n b\n-gone\n c"
    result = sync(findings: [removed('line' => 9)], patch:, texts: { 'app.rb' => AFTER_REMOVAL })

    assert_empty kinds(result)
    assert_match(/removes several identical lines/, result['plan']['problems'].first)
  end

  def test_a_removed_line_the_pull_request_as_a_whole_keeps_is_a_problem_not_an_action
    result = removed_sync(findings: [removed('line_text' => 'kept')])

    assert_empty kinds(result)
    assert_match(/is a removed line, and the pull request as a whole does not remove it/, result['plan']['problems'].first)
  end

  def test_the_preview_says_the_comment_is_on_a_removed_line
    assert_match(/add_to_review f1 app\.rb:2 \(removed line\)/, removed_sync['report'])
  end

  def test_the_confirm_hash_changes_with_the_side
    left = removed_sync(findings: [removed('decision' => 'post_now')])['plan']['public_hash']
    right = removed_sync(findings: [removed('decision' => 'post_now').except('side')])['plan']['public_hash']

    refute_nil left
    refute_equal left, right
  end

  def test_my_pending_comment_on_the_left_side_links_to_the_left_finding
    result = removed_sync(findings: [removed('decision' => 'open')], comments: [pending_comment('line' => 2, 'side' => 'LEFT')])

    assert_equal 'pending', result['docs']['gh/f1']['state']
  end

  def test_my_pending_comment_on_the_left_side_does_not_link_to_a_new_file_finding_on_the_same_number
    result = removed_sync(findings: [finding('line' => 2, 'line_text' => 'b')], comments: [pending_comment('line' => 2, 'side' => 'LEFT')])

    assert_nil result['docs']['gh/f1']
  end

  def test_a_removed_line_posted_straight_to_github_goes_on_the_left_side
    finding = removed('decision' => 'post_now')
    hash = removed_sync(findings: [finding])['plan']['public_hash']
    removed_sync(findings: [finding], apply: 'public', confirm: hash)
    posted = @github.comments.last

    assert_equal ['LEFT', 2], posted.values_at('side', 'line')
  end

end
