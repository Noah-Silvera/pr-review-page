require 'minitest/autorun'
require 'open3'
require 'json'

class PageProofLadderTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FOUND = 'a' * 10 + '1111'
  NOW = 'b' * 10 + '2222'
  FINDING_COMMIT = 'c' * 40
  PUSHES = [
    { 'n' => 1, 'head' => FOUND, 'commits' => [{ 'sha' => 'd' * 40, 'title' => 'Other' }, { 'sha' => FINDING_COMMIT, 'title' => 'Mine' }] },
    { 'n' => 2, 'head' => NOW, 'commits' => [{ 'sha' => 'e' * 40, 'title' => 'Mine again' }] }
  ].freeze

  def extract
    functions = %w[proofView proofModel pushIndex].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }
    short = PAGE[/^const short = .*$/] or flunk 'const short not found'
    rungs = PAGE[/^const PROOF_RUNGS = \[.*?^\];$/m] or flunk 'const PROOF_RUNGS not found'
    dismisses = PAGE[/^const dismissesOnAgree = .*$/] or flunk 'const dismissesOnAgree not found'
    [short, rungs, dismisses, *functions].join("\n")
  end

  def model(finding, check, pushes: PUSHES, can_edit: true, repro: false)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    args = [finding, check, pushes, can_edit, repro].map { |a| JSON.generate(a) }.join(', ')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(proofModel(#{args})));")
    assert status.success?, err
    JSON.parse(out)
  end

  def finding(extra = {})
    { 'id' => 'f3', 'commit' => FINDING_COMMIT, 'tag' => 'non-blocking' }.merge(extra)
  end

  def spec_decides_partly
    { 'head' => NOW, 'verdict' => 'partly', 'decided_by' => ['spec'], 'rungs' => {
      'spec' => { 'status' => 'partly', 'examples' => [{ 'name' => 'a', 'was' => 'fails', 'now' => 'passes' }] },
      'walk' => { 'status' => 'not_needed' }, 'reading' => { 'status' => 'looks_fixed', 'text' => 'x' }
    } }
  end

  def rung(m, key) = m['rungs'].find { |r| r['key'] == key }

  def test_a_spec_decided_partly_marks_the_spec_and_offers_to_walk_it_anyway
    m = model(finding('tag' => 'blocking'), spec_decides_partly)
    assert_equal({ 'label' => 'Partly fixed', 'cls' => 'chip-partly' }, m['verdict'])
    assert_equal 'Decided by the reproduction', m['decidedBy']
    assert_equal [1, 2, 3], m['rungs'].map { |r| r['n'] }
    assert_equal [%w[spec walk reading], [true, false, false]], [m['rungs'].map { |r| r['key'] }, m['rungs'].map { |r| r['decides'] }]
    assert_equal ['Reproduction', 'Manual reproduction', "Claude's reading"], m['rungs'].map { |r| r['name'] }
    assert_equal 'Walk it anyway', rung(m, 'walk')['ask']
    assert_nil rung(m, 'spec')['ask']
    assert_nil rung(m, 'reading')['ask']
    assert_equal 'Agree: Partly fixed', m['agreeLabel']
  end

  def test_agreeing_with_a_fixed_verdict_says_it_dismisses_the_finding
    %w[fixed looks_fixed].each do |verdict|
      check = { 'head' => NOW, 'verdict' => verdict, 'decided_by' => ['reading'], 'rungs' => { 'reading' => { 'status' => verdict } } }
      assert_match(/\AAgree: .*\. Dismissed finding\.\z/, model(finding, check)['agreeLabel'])
    end
  end

  def test_a_conflict_decided_by_spec_and_walk_marks_both
    check = { 'head' => NOW, 'verdict' => 'conflict', 'decided_by' => %w[spec walk], 'rungs' => {
      'spec' => { 'status' => 'fixed' }, 'walk' => { 'status' => 'not_fixed' }, 'reading' => { 'status' => 'looks_fixed' }
    } }
    m = model(finding('tag' => 'blocking'), check)
    assert_equal [true, true, false], m['rungs'].map { |r| r['decides'] }
    assert_equal 'Reproduction and Walk disagree', m['decidedBy']
    assert_nil rung(m, 'walk')['ask']
  end

  def test_a_reading_only_verdict_has_no_decider_marked
    check = { 'head' => NOW, 'verdict' => 'looks_fixed', 'decided_by' => [], 'rungs' => { 'spec' => { 'status' => 'none' }, 'walk' => { 'status' => 'none' }, 'reading' => { 'status' => 'looks_fixed' } } }
    m = model(finding('tag' => 'blocking'), check)
    assert_equal [false, false, false], m['rungs'].map { |r| r['decides'] }
    assert_equal 'Nothing could decide', m['decidedBy']
    assert_equal({ 'label' => 'Looks fixed · not proven', 'cls' => 'chip-fixed' }, m['verdict'])
    assert_equal ['Not available', 'Not available', 'Looks fixed · not proven'], m['rungs'].map { |r| r['label'] }
  end

  def test_a_non_blocking_finding_with_no_repro_may_try_writing_one_and_a_blocking_one_may_not
    assert_equal 'Try writing one', rung(model(finding, spec_decides_partly), 'spec')['ask']
    assert_nil rung(model(finding('tag' => 'blocking'), spec_decides_partly), 'spec')['ask']
    assert_nil rung(model(finding, spec_decides_partly, repro: true), 'spec')['ask']
  end

  def test_a_viewer_who_cannot_edit_gets_no_asks
    m = model(finding, spec_decides_partly, can_edit: false)
    assert_equal [nil, nil, nil], m['rungs'].map { |r| r['ask'] }
  end

  def test_meta_numbers_the_pushes_when_the_log_matches
    m = model(finding, spec_decides_partly)
    assert_equal({ 'id' => 'f3', 'foundPush' => 1, 'nowPush' => 2, 'foundSha' => FOUND[0, 10], 'nowSha' => NOW[0, 10] }, m['meta'])
    assert_equal({ 'was' => 'Push 1 · where found', 'now' => 'Push 2 · now' }, m['headers'])
  end

  def test_meta_falls_back_to_the_commit_and_check_head_without_a_push_log
    m = model(finding, spec_decides_partly, pushes: [])
    assert_equal({ 'id' => 'f3', 'foundPush' => nil, 'nowPush' => nil, 'foundSha' => FINDING_COMMIT[0, 10], 'nowSha' => NOW[0, 10] }, m['meta'])
    assert_equal({ 'was' => 'Was', 'now' => 'Now' }, m['headers'])
  end

  def test_meta_falls_back_when_no_push_matches
    m = model(finding('commit' => 'f' * 40), spec_decides_partly.merge('head' => 'z' * 40))
    assert_nil m['meta']['foundPush']
    assert_nil m['meta']['nowPush']
    assert_equal ['f' * 10, 'z' * 10], [m['meta']['foundSha'], m['meta']['nowSha']]
  end

  def test_the_page_renders_the_ladder_for_a_checked_finding_and_drops_the_old_proof_card
    assert_includes PAGE, 'proofSection(f, check, m)'
    refute_includes PAGE, 'function proofCard('
    refute_includes PAGE, 'S.writtenOpen'
  end

  def test_the_comment_card_sits_above_the_verdict_and_the_explainer_line_is_gone
    branch = PAGE[/^function findingView\(.*?^}$/m]
    assert_operator branch.index('prose, comment, askedRow(f), ...proofSection'), :<, branch.index('callCard(f, m)')
    refute_includes PAGE, 'Checked strongest first'
  end
end
