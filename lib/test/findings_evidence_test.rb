require_relative 'repro_fixture'
require_relative '../findings_check'
require_relative '../findings_edit'

class FindingsEvidenceTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Check = GenerateReviewArtifact::FindingsCheck
  Edit = GenerateReviewArtifact::FindingsEdit
  Evidence = GenerateReviewArtifact::Evidence
  KEY = 'acme/shop/7'.freeze
  APP = 'https://qa-pr-7.example.com'.freeze
  STEPS = "1. Open #{APP}/cart".freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>' })
    @dir = Dir.mktmpdir
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => "#{APP}/", 'sha' => 'h1', 'checked' => true } } })
    seed('f1', reproduction_steps: STEPS)
    seed('f2')
    seed('f3')
    seed('f4')
    seed('f5', source: 'github')
    @site.touch(KEY, 'findings/f6', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 6, 'subject' => 'Old page', 'decision' => 'open' })
    runner('f2', 'verdict' => 'reproduced')
    runner('f3', 'verdict' => 'not_attempted', 'reason' => 'needs production data')
  end

  def runner(id, data) = @site.touch(KEY, "reproduction/#{id}-runner", { 'finding' => id, 'name' => 'runner', 'title' => 'x' }.merge(data))

  def test_an_old_repro_doc_does_not_take_a_finding_off_the_incomplete_list
    @site.touch(KEY, 'repro/f4', { 'verdict' => 'reproduced' })
    assert_includes JSON.parse(check('--json'))['incomplete'].map { it['id'] }, 'f4'
  end

  def test_a_reproduction_that_ran_takes_a_finding_off_the_incomplete_list
    @site.touch(KEY, 'reproduction/f4-script', { 'finding' => 'f4', 'name' => 'script', 'verdict' => 'reproduced', 'runs' => [{ 'label' => 'head', 'result' => 'fail' }] })
    refute_includes JSON.parse(check('--json'))['incomplete'].map { it['id'] }, 'f4'
  end

  def test_a_runner_reproduction_that_was_skipped_keeps_its_reason_on_the_incomplete_list
    @site.touch(KEY, 'reproduction/f4-runner', { 'finding' => 'f4', 'name' => 'runner', 'title' => 'Not attempted by the runner', 'verdict' => 'not_attempted', 'reason' => 'needs a live card' })
    reasons = JSON.parse(check('--json'))['incomplete'].to_h { [it['id'], it['reason']] }

    assert_match(/the repro was skipped: needs a live card/, reasons['f4'])
  end

  def teardown = FileUtils.remove_entry(@dir)

  def seed(id, **data)
    base = { 'source' => 'claude', 'behavior_claim' => true, 'file' => 'a.rb', 'line' => id[1..].to_i, 'subject' => "Subject #{id}", 'decision' => 'open' }
    @site.touch(KEY, "findings/#{id}", base.merge(data.transform_keys(&:to_s)))
  end

  def text_file(text)
    File.join(@dir, "f#{Dir.children(@dir).size}.txt").tap { File.write(it, text) }
  end

  def check(*args) = capture_io { @code = Check.run([KEY, *args], site: @site) }.first

  def edit(*args) = capture_io { Edit.run([KEY, *args], site: @site) }.first

  def finding(id) = @site.doc(KEY, 'findings', id)['data']

  def test_check_lists_the_skipped_the_empty_and_the_flagged_steps
    out = check
    assert_equal 1, @code
    assert_equal ["review app: #{APP}/",
                  "f3  a.rb:3  Subject f3  — claims behaviour: add reproduction steps or a reproduction that runs (the repro was skipped: needs production data)",
                  "f4  a.rb:4  Subject f4  — claims behaviour: add reproduction steps or a reproduction that runs",
                  "f2  a.rb:2  Subject f2  — reproduced with no steps: add manual steps on the review app #{APP}/",
                  '2 incomplete',
                  '1 steps flagged'], out.lines.map(&:chomp)
  end

  def test_check_with_the_rule_off_lists_nothing_and_passes
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => "#{APP}/" }, 'reproductions' => false } })
    out = check

    assert_equal 0, @code
    assert_equal ["reproduction rule: off (the repository's reproductions key was off when the page was built)", "review app: #{APP}/", '0 incomplete', '0 steps flagged'], out.lines.map(&:chomp)
    assert_equal [false, [], []], JSON.parse(check('--json')).values_at('reproductions', 'incomplete', 'steps')
  end

  def test_check_with_the_rule_on_or_unrecorded_applies_it
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => "#{APP}/" }, 'reproductions' => true } })
    assert_equal [true, %w[f3 f4]], JSON.parse(check('--json')).then { [it['reproductions'], it['incomplete'].map { |row| row['id'] }] }
  end

  def test_check_json
    out = check('--json')
    assert_equal 1, @code
    assert_equal %w[f3 f4], JSON.parse(out)['incomplete'].map { it['id'] }
    assert_equal %w[id file line subject reason], JSON.parse(out)['incomplete'].first.keys
    assert_equal({ 'url' => "#{APP}/", 'sha' => 'h1', 'checked' => true }, JSON.parse(out)['review_app'])
    assert_equal [{ 'id' => 'f2', 'file' => 'a.rb', 'line' => 2, 'subject' => 'Subject f2', 'reason' => "#{Evidence::SPEC_ONLY} #{APP}/", 'fixable' => true }], JSON.parse(out)['steps']
  end

  def test_check_exits_one_for_a_fixable_steps_problem_alone
    edit('f3', '--behavior-claim', 'no')
    edit('f4', '--behavior-claim', 'no')
    out = check
    assert_equal 1, @code
    assert_equal "0 incomplete\n1 steps flagged\n", out.lines.last(2).join
  end

  def test_check_prints_a_non_fixable_steps_problem_without_failing
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => nil, 'sha' => 'h1', 'checked' => true, 'reason' => 'GitHub records no deployment for this PR' } } })
    edit('f3', '--behavior-claim', 'no')
    edit('f4', '--behavior-claim', 'no')
    runner('f2', 'verdict' => 'not_reproduced')
    out = check

    assert_equal 0, @code
    assert_equal ['review app: none (GitHub records no deployment for this PR)',
                  'f1  a.rb:1  Subject f1  — no review app for the PR head (GitHub records no deployment for this PR): the steps must say so; flagged for the reviewer',
                  '0 incomplete', '1 steps flagged'], out.lines.map(&:chomp)
  end

  def test_check_on_a_page_without_a_review_app_lookup_says_so
    @site.touch(KEY, 'review/meta', { 'pr' => {} })
    out = check

    assert_equal 'review app: none (not looked up)', out.lines.first.chomp
    assert_includes out, "f1  a.rb:1  Subject f1  — #{Evidence::NOT_LOOKED_UP}"
  end

  def test_check_on_a_page_without_a_meta_doc_still_runs
    site = FakeSite.new
    site.put_page(KEY, { 'index.html' => '' })
    site.touch(KEY, 'findings/f1', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 1, 'subject' => 's', 'decision' => 'open' })
    code = nil
    out, = capture_io { code = Check.run([KEY], site:) }

    assert_equal 0, code
    assert_equal ['review app: none (not looked up)', '0 incomplete', '0 steps flagged'], out.lines.map(&:chomp)
  end

  def test_check_flags_steps_that_do_not_link_the_review_app
    seed('f8', reproduction_steps: '1. Open https://other.example.com/cart')
    out = check

    assert_equal 1, @code
    assert_includes out, "f8  a.rb:8  Subject f8  — #{Evidence::NOT_LINKED} #{APP}/"
  end

  def test_edit_with_steps_clears_check
    assert_match(/f3: updated reproduction_steps/, edit('f3', '--steps-file', text_file("#{STEPS}\n")))
    edit('f4', '--steps-file', text_file(STEPS))
    edit('f2', '--steps-file', text_file(STEPS))
    out = check
    assert_equal 0, @code
    assert_equal "review app: #{APP}/\n0 incomplete\n0 steps flagged\n", out
  end

  def test_edit_changes_only_the_given_fields
    edit('f4', '--steps-file', text_file("1. Do that\n"))
    assert_equal '1. Do that', finding('f4')['reproduction_steps']
    assert_equal 'Subject f4', finding('f4')['subject']
    assert_equal true, finding('f4')['behavior_claim']
  end

  def test_edit_behavior_claim_no_clears_check
    assert_match(/f4: updated behavior_claim/, edit('f4', '--behavior-claim', 'no'))
    assert_equal false, finding('f4')['behavior_claim']
    edit('f3', '--behavior-claim', 'no')
    edit('f2', '--steps-file', text_file(STEPS))
    check
    assert_equal 0, @code
  end

  def test_edit_impact_and_steps_together
    assert_match(/f4: updated impact, reproduction_steps/, edit('f4', '--steps-file', text_file('1. Go'), '--impact-file', text_file('Shoppers are charged twice')))
    assert_equal 'Shoppers are charged twice', finding('f4')['impact']
  end

  def test_edit_without_an_option_is_refused
    assert_raises(Refused) { edit('f4') }
  end

  def test_edit_unknown_finding_is_refused
    assert_raises(Refused) { edit('f99', '--behavior-claim', 'no') }
  end

  def test_edit_github_finding_is_refused
    assert_raises(Refused) { edit('f5', '--behavior-claim', 'no') }
    assert_nil finding('f5')['reproduction_steps']
  end

  def test_edit_finalized_finding_is_refused
    seed('f7', finalized: true)
    assert_raises(Refused) { edit('f7', '--behavior-claim', 'no') }
  end

  def test_edit_posted_finding_is_refused
    @site.touch(KEY, 'gh/f4', { 'state' => 'posted' })
    assert_raises(Refused) { edit('f4', '--behavior-claim', 'no') }
    assert_equal true, finding('f4')['behavior_claim']
  end

  def test_edit_pending_finding_is_allowed
    @site.touch(KEY, 'gh/f4', { 'state' => 'pending' })
    edit('f4', '--behavior-claim', 'no')
    assert_equal false, finding('f4')['behavior_claim']
  end

  def test_edit_blank_file_is_refused
    assert_raises(Refused) { edit('f4', '--steps-file', text_file(" \n")) }
    assert_nil finding('f4')['reproduction_steps']
  end

  def test_edit_missing_file_is_refused
    assert_raises(Refused) { edit('f4', '--steps-file', File.join(@dir, 'none.txt')) }
  end

  def test_edit_bad_claim_value_is_refused
    assert_raises(Refused) { edit('f4', '--behavior-claim', 'maybe') }
  end

  C1_TEXT = "a\nmeant\n}\n".freeze
  HEAD_TEXT = "new\na\nmeant\n}\n".freeze

  def page_with_data
    data = { 'head' => { 'sha' => 'h1', 'files' => [{ 'path' => 'a.rb', 'blob' => 'head-a' }] },
             'commits' => [{ 'sha' => 'c1', 'files' => [{ 'path' => 'a.rb', 'blob' => 'c1-a' }] }],
             'blobs' => { 'head-a' => HEAD_TEXT, 'c1-a' => C1_TEXT } }
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) }, replace: true)
    @site.touch(KEY, 'findings/f7', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 4, 'line_text' => '}', 'commit' => 'c1', 'subject' => 's', 'decision' => 'open' })
  end

  def test_edit_line_maps_a_head_line_onto_the_findings_commit
    page_with_data
    out = edit('f7', '--line', '3')

    assert_equal "f7: updated line\n", out
    assert_equal ['c1', 2, 'meant', 'commit', true], finding('f7').values_at('commit', 'line', 'line_text', 'line_basis', 'line_set')
  end

  def test_edit_line_on_a_commit_the_page_does_not_hold_moves_the_finding_to_the_head
    page_with_data
    @site.touch(KEY, 'findings/f7', finding('f7').merge('commit' => 'zz'))
    edit('f7', '--line', '3')

    assert_equal ['h1', 3, 'meant', true], finding('f7').values_at('commit', 'line', 'line_text', 'line_set')
  end

  def test_edit_line_outside_the_head_file_is_refused
    page_with_data

    assert_raises(Refused) { edit('f7', '--line', '99') }
    assert_raises(Refused) { edit('f7', '--line', '0') }
    assert_equal 4, finding('f7')['line']
  end

  def test_edit_line_on_a_file_the_head_does_not_have_is_refused
    page_with_data
    @site.touch(KEY, 'findings/f7', finding('f7').merge('file' => 'gone.rb'))

    assert_match(/not in the PR head/, assert_raises(Refused) { edit('f7', '--line', '1') }.message)
  end

  def test_edit_line_on_a_finalized_or_posted_finding_is_refused
    page_with_data
    @site.touch(KEY, 'findings/f7', finding('f7').merge('finalized' => true))
    assert_raises(Refused) { edit('f7', '--line', '3') }
    @site.touch(KEY, 'findings/f7', finding('f7').merge('finalized' => false))
    @site.touch(KEY, 'gh/f7', { 'state' => 'posted' })
    assert_raises(Refused) { edit('f7', '--line', '3') }
    assert_equal 4, finding('f7')['line']
  end

  def test_edit_line_without_the_page_data_is_refused
    seed('f7')

    assert_match(/no review-data.json/, assert_raises(Refused) { edit('f7', '--line', '3') }.message)
  end

  def test_edit_retries_after_a_version_conflict
    @site.before_write = -> { @site.touch(KEY, 'findings/f4', finding('f4').merge('subject' => 'Changed')) }
    edit('f4', '--behavior-claim', 'no')
    assert_equal 'Changed', finding('f4')['subject']
    assert_equal false, finding('f4')['behavior_claim']
  end

  def test_check_on_an_unreachable_site_raises_unreachable
    site = Object.new
    site.define_singleton_method(:docs) { |*| raise GenerateReviewArtifact::Site::Unreachable, 'down' }
    assert_raises(GenerateReviewArtifact::Site::Unreachable) { Check.run([KEY], site:) }
  end

  def test_check_without_a_key_is_refused
    assert_raises(Refused) { Check.run([], site: @site) }
  end
end
