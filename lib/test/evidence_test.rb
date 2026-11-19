require 'minitest/autorun'
require_relative '../evidence'

class EvidenceTest < Minitest::Test
  Evidence = GenerateReviewArtifact::Evidence

  def finding(**data) = { 'source' => 'claude', 'behavior_claim' => true, 'decision' => 'open', 'reproduction_steps' => '' }.merge(data.transform_keys(&:to_s))

  def test_a_behaviour_claim_with_nothing_is_missing
    assert Evidence.missing?(finding, nil)
  end

  def test_a_finding_built_before_the_claim_was_recorded_is_never_missing
    refute Evidence.missing?(finding.tap { it.delete('behavior_claim') }, nil)
  end

  def test_a_finding_that_does_not_claim_behaviour_is_never_missing
    refute Evidence.missing?(finding(behavior_claim: false), nil)
  end

  def test_a_finding_that_is_not_claude_s_is_never_missing
    refute Evidence.missing?(finding(source: 'github'), nil)
    refute Evidence.missing?(finding(source: 'reviewer'), nil)
  end

  def test_a_dropped_finding_is_never_missing
    refute Evidence.missing?(finding(decision: 'dropped'), nil)
  end

  def test_reproduction_steps_are_enough
    refute Evidence.missing?(finding(reproduction_steps: "1. Open the cart\n2. Remove the item"), nil)
  end

  def test_blank_steps_are_not_enough
    assert Evidence.missing?(finding(reproduction_steps: " \n "), nil)
    assert Evidence.missing?(finding(reproduction_steps: nil), nil)
  end

  def test_a_spec_repro_that_ran_is_enough
    refute Evidence.missing?(finding, { 'verdict' => 'reproduced' })
    refute Evidence.missing?(finding, { 'verdict' => 'not_reproduced' })
  end

  def test_a_skipped_repro_is_missing
    assert Evidence.missing?(finding, { 'verdict' => 'not_attempted', 'reason' => 'needs production data' })
  end

  def test_a_repro_that_could_not_check_is_missing
    assert Evidence.missing?(finding, { 'verdict' => 'could_not_check' })
  end

  def test_steps_win_over_a_skipped_repro
    refute Evidence.missing?(finding(reproduction_steps: '1. Do it'), { 'verdict' => 'not_attempted', 'reason' => 'x' })
  end

  def test_a_record_that_is_not_a_hash_counts_as_none
    assert Evidence.missing?(finding, 'reproduced')
  end

  def test_reason_without_a_record
    assert_equal 'claims behaviour: add reproduction steps or a spec repro that runs', Evidence.reason(nil)
  end

  def test_reason_for_a_skipped_repro_gives_why
    assert_includes Evidence.reason({ 'verdict' => 'not_attempted', 'reason' => 'needs production data' }), 'the repro was skipped: needs production data'
  end

  def test_reason_for_a_repro_that_could_not_run
    assert_includes Evidence.reason({ 'verdict' => 'could_not_check' }), 'the spec repro could not run'
  end
end
