require_relative 'repro_fixture'
require_relative '../findings_combine'

class FindingsCombineTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Combine = GenerateReviewArtifact::FindingsCombine

  def setup = setup_repro

  def teardown = teardown_repro

  def finding(id, **extra)
    { 'id' => id, 'commit' => 'c1', 'label' => 'issue', 'tag' => 'non-blocking', 'confidence' => 'plausible', 'file' => 'a.rb', 'line' => 3,
      'subject' => "subject #{id}", 'explanation' => "explanation #{id}", 'impact' => "impact #{id}", 'behavior_claim' => false }.merge(extra.transform_keys(&:to_s))
  end

  def doc(findings) = { 'pr' => { 'repo' => 'acme/shop', 'number' => 7 }, 'commits' => [], 'findings' => findings, 'dropped' => [] }

  def decision(ids, subject: 'combined', explanation: 'both rules apply', impact: 'both rules break', **extra) = { 'ids' => ids, 'subject' => subject, 'explanation' => explanation, 'impact' => impact }.merge(extra.transform_keys(&:to_s))

  def out_file = File.join(@tmp, 'out.json')

  def combine(findings, decisions)
    findings_file = File.join(@tmp, 'f.json')
    decisions_file = File.join(@tmp, 'd.json')
    File.write(findings_file, JSON.generate(doc(findings)))
    File.write(decisions_file, JSON.generate(decisions))
    printed = capture_io { Combine.run(['--findings', findings_file, '--decisions', decisions_file, '--out', out_file]) }.first
    [JSON.parse(File.read(out_file)), printed]
  end

  def test_members_fold_into_the_first_and_ids_are_renumbered
    merged, printed = combine([finding('f1'), finding('f2', line: 4), finding('f3', line: 50)], [decision(%w[f2 f1])])

    assert_equal %w[f1 f2], merged['findings'].map { it['id'] }
    assert_equal ['combined', 'explanation f3'], merged['findings'].map { it['subject'] == 'combined' ? 'combined' : it['explanation'] }
    assert_equal 4, merged['findings'][0]['line']
    assert_empty merged['dropped']
    assert_equal "2 findings written to #{out_file} (1 combined)\n", printed
  end

  def test_reproductions_of_every_member_move_to_the_combined_finding
    spec = { 'name' => 'spec', 'title' => 'Spec', 'verdict' => 'not_attempted', 'reason' => 'no stack' }
    merged, = combine([finding('f1', reproductions: [spec]), finding('f2', reproductions: [spec.merge('title' => 'Other')]), finding('f3')], [decision(%w[f1 f2])])

    assert_equal [%w[spec Spec], %w[spec-2 Other]], merged['findings'][0]['reproductions'].map { it.values_at('name', 'title') }
    refute_includes merged['findings'][1], 'reproductions'
  end

  def test_label_is_the_most_severe
    merged, = combine([finding('f1', label: 'nitpick'), finding('f2', label: 'suggestion'), finding('f3', label: 'praise')], [decision(%w[f1 f2 f3])])

    assert_equal 'suggestion', merged['findings'][0]['label']
  end

  def test_a_blocking_member_makes_the_result_blocking
    merged, = combine([finding('f1', tag: 'deferred', deferred_to: 'layer 3'), finding('f2', tag: 'blocking')], [decision(%w[f1 f2])])

    assert_equal 'blocking', merged['findings'][0]['tag']
    assert_equal 'layer 3', merged['findings'][0]['deferred_to']
  end

  def test_tag_and_deferred_to_stay_with_the_base_without_a_blocking_member
    merged, = combine([finding('f1', tag: 'deferred', deferred_to: 'layer 3'), finding('f2', tag: 'if-minor')], [decision(%w[f1 f2])])

    assert_equal ['deferred', 'layer 3'], merged['findings'][0].values_at('tag', 'deferred_to')
  end

  def test_confidence_is_the_best
    merged, = combine([finding('f1', confidence: 'not_reproduced'), finding('f2', confidence: 'verified'), finding('f3', confidence: 'plausible')], [decision(%w[f1 f2 f3])])

    assert_equal 'verified', merged['findings'][0]['confidence']
  end

  def test_found_by_is_unioned_and_members_are_recorded
    merged, = combine(
      [finding('f1', found_by: %w[a], merged_from: [{ 'found_by' => ['z'], 'subject' => 'old', 'explanation' => 'old d', 'impact' => 'old i' }]), finding('f2', found_by: %w[b a]), finding('f3', found_by: %w[c])],
      [decision(%w[f1 f2 f3])]
    )
    kept = merged['findings'][0]

    assert_equal %w[a b c], kept['found_by']
    assert_equal [{ 'found_by' => ['z'], 'subject' => 'old', 'explanation' => 'old d', 'impact' => 'old i' },
                  { 'found_by' => %w[b a], 'subject' => 'subject f2', 'explanation' => 'explanation f2', 'impact' => 'impact f2', 'behavior_claim' => false },
                  { 'found_by' => ['c'], 'subject' => 'subject f3', 'explanation' => 'explanation f3', 'impact' => 'impact f3', 'behavior_claim' => false }], kept['merged_from']
  end

  def test_no_decisions_changes_nothing
    merged, printed = combine([finding('f1')], [])

    assert_equal 1, merged['findings'].size
    assert_includes printed, '(0 combined)'
  end

  def test_unknown_id_is_refused
    assert_raises(Refused) { combine([finding('f1')], [decision(%w[f1 f9])]) }
  end

  def test_id_in_two_decisions_is_refused
    error = assert_raises(Refused) { combine([finding('f1'), finding('f2'), finding('f3')], [decision(%w[f1 f2]), decision(%w[f2 f3])]) }

    assert_includes error.message, 'f2'
  end

  def test_fewer_than_two_ids_is_refused
    assert_raises(Refused) { combine([finding('f1')], [decision(%w[f1])]) }
    assert_raises(Refused) { combine([finding('f1')], [decision(%w[f1 f1])]) }
  end

  def test_empty_subject_is_refused
    assert_raises(Refused) { combine([finding('f1'), finding('f2')], [decision(%w[f1 f2], subject: ' ')]) }
  end

  def test_empty_impact_is_refused
    assert_raises(Refused) { combine([finding('f1'), finding('f2')], [decision(%w[f1 f2], impact: ' ')]) }
  end

  def test_the_kept_finding_takes_the_decisions_impact
    merged, = combine([finding('f1'), finding('f2')], [decision(%w[f1 f2], impact: 'a customer is charged twice')])

    assert_equal 'a customer is charged twice', merged['findings'][0]['impact']
  end

  def test_the_kept_finding_claims_behaviour_when_any_member_does
    merged, = combine([finding('f1'), finding('f2', behavior_claim: true)], [decision(%w[f1 f2])])

    assert merged['findings'][0]['behavior_claim']
  end

  def test_no_member_claiming_behaviour_stays_false
    merged, = combine([finding('f1'), finding('f2')], [decision(%w[f1 f2])])

    assert_equal false, merged['findings'][0]['behavior_claim']
  end

  def test_a_decision_behavior_claim_overrides
    merged, = combine([finding('f1', behavior_claim: true), finding('f2', behavior_claim: true)], [decision(%w[f1 f2], behavior_claim: false)])

    assert_equal false, merged['findings'][0]['behavior_claim']
  end

  def test_steps_come_from_the_decision_first
    merged, = combine([finding('f1', reproduction_steps: '1. a'), finding('f2')], [decision(%w[f1 f2], reproduction_steps: '1. combined')])

    assert_equal '1. combined', merged['findings'][0]['reproduction_steps']
  end

  def test_steps_fall_back_to_the_first_member_with_steps
    merged, = combine([finding('f1', reproduction_steps: ' '), finding('f2', reproduction_steps: '1. b'), finding('f3', reproduction_steps: '1. c')], [decision(%w[f1 f2 f3], reproduction_steps: ' ')])

    assert_equal '1. b', merged['findings'][0]['reproduction_steps']
  end

  def test_steps_are_absent_when_no_one_has_any
    merged, = combine([finding('f1'), finding('f2')], [decision(%w[f1 f2])])

    refute_includes merged['findings'][0], 'reproduction_steps'
  end

  def test_merged_from_keeps_the_behavior_fields_present_on_the_member
    merged, = combine([finding('f1'), finding('f2', behavior_claim: true, reproduction_steps: '1. b'), finding('f3')], [decision(%w[f1 f2 f3])])
    entries = merged['findings'][0]['merged_from']

    assert_equal [true, '1. b'], entries[0].values_at('behavior_claim', 'reproduction_steps')
    refute_includes entries[1], 'reproduction_steps'
  end

  def test_a_decision_and_findings_written_with_discussion_are_accepted
    old = ->(id) { finding(id).except('explanation').merge('discussion' => "old #{id}") }
    merged, = combine([old.call('f1'), old.call('f2')], [decision(%w[f1 f2]).except('explanation').merge('discussion' => 'old combined')])

    assert_equal 'old combined', merged['findings'][0]['explanation']
    assert_equal [{ 'found_by' => [], 'subject' => 'subject f2', 'explanation' => 'old f2', 'impact' => 'impact f2', 'behavior_claim' => false }], merged['findings'][0]['merged_from']
  end

  def test_empty_explanation_fails_the_schema
    assert_raises(Refused) { combine([finding('f1'), finding('f2')], [decision(%w[f1 f2], explanation: '')]) }
  end

  def test_missing_arguments_are_refused
    assert_raises(Refused) { Combine.run(['--out', out_file]) }
  end
end
