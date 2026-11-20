require_relative 'repro_fixture'
require_relative '../findings_check'
require_relative '../findings_edit'

class FindingsEvidenceTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Check = GenerateReviewArtifact::FindingsCheck
  Edit = GenerateReviewArtifact::FindingsEdit
  KEY = 'acme/shop/7'.freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>' })
    @dir = Dir.mktmpdir
    seed('f1', reproduction_steps: '1. Open the cart')
    seed('f2')
    seed('f3')
    seed('f4')
    seed('f5', source: 'github')
    @site.touch(KEY, 'findings/f6', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 6, 'subject' => 'Old page', 'decision' => 'open' })
    @site.touch(KEY, 'repro/f2', { 'verdict' => 'reproduced' })
    @site.touch(KEY, 'repro/f3', { 'verdict' => 'not_attempted', 'reason' => 'needs production data' })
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

  def test_check_lists_the_skipped_and_the_empty_ones
    out = check
    assert_equal 1, @code
    assert_equal ["f3  a.rb:3  Subject f3  — claims behaviour: add reproduction steps or a spec repro that runs (the repro was skipped: needs production data)",
                  "f4  a.rb:4  Subject f4  — claims behaviour: add reproduction steps or a spec repro that runs",
                  '2 incomplete'], out.lines.map(&:chomp)
  end

  def test_check_json
    out = check('--json')
    assert_equal 1, @code
    assert_equal %w[f3 f4], JSON.parse(out)['incomplete'].map { it['id'] }
    assert_equal %w[id file line subject reason], JSON.parse(out)['incomplete'].first.keys
  end

  def test_edit_with_steps_clears_check
    assert_match(/f3: updated reproduction_steps/, edit('f3', '--steps-file', text_file("1. Do it\n")))
    edit('f4', '--steps-file', text_file('1. Do that'))
    out = check
    assert_equal 0, @code
    assert_equal "0 incomplete\n", out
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
