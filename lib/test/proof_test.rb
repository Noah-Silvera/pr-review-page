require 'minitest/autorun'
require_relative '../proof'

class ProofTest < Minitest::Test
  Proof = GenerateReviewArtifact::Proof

  def combine(spec: 'none', walk: 'none', reading: 'cant_tell', behavior_claim: true) = Proof.combine(spec:, walk:, reading:, behavior_claim:)

  def test_the_spec_decides_each_of_its_decisive_results
    %w[fixed partly not_fixed].each do |spec|
      assert_equal({ 'verdict' => spec, 'decided_by' => ['spec'], 'walk' => 'not_needed' }, combine(spec:), spec)
    end
  end

  def test_the_spec_decides_over_a_walk_that_agrees_or_is_undecided
    assert_equal({ 'verdict' => 'fixed', 'decided_by' => ['spec'], 'walk' => 'fixed' }, combine(spec: 'fixed', walk: 'fixed'))
    assert_equal({ 'verdict' => 'fixed', 'decided_by' => ['spec'], 'walk' => 'cant_tell' }, combine(spec: 'fixed', walk: 'cant_tell'))
  end

  def test_the_walk_decides_when_the_spec_is_cant_tell_or_none
    %w[cant_tell none].each do |spec|
      assert_equal({ 'verdict' => 'fixed', 'decided_by' => ['walk'], 'walk' => 'fixed' }, combine(spec:, walk: 'fixed'))
      assert_equal({ 'verdict' => 'not_fixed', 'decided_by' => ['walk'], 'walk' => 'not_fixed' }, combine(spec:, walk: 'not_fixed'))
    end
  end

  def test_a_spec_and_a_walk_that_disagree_are_a_conflict_either_way_round
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[spec walk], 'walk' => 'not_fixed' }, combine(spec: 'fixed', walk: 'not_fixed'))
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[spec walk], 'walk' => 'fixed' }, combine(spec: 'not_fixed', walk: 'fixed'))
  end

  def test_partly_never_conflicts_with_a_walk
    assert_equal({ 'verdict' => 'partly', 'decided_by' => ['spec'], 'walk' => 'fixed' }, combine(spec: 'partly', walk: 'fixed'))
    assert_equal({ 'verdict' => 'partly', 'decided_by' => ['spec'], 'walk' => 'not_fixed' }, combine(spec: 'partly', walk: 'not_fixed'))
  end

  def test_partly_never_conflicts_with_a_reading
    %w[looks_fixed looks_not_fixed].each { assert_equal 'partly', combine(spec: 'partly', reading: it)['verdict'] }
  end

  def test_a_reading_against_the_spec_is_a_conflict
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[spec reading], 'walk' => 'not_needed' }, combine(spec: 'fixed', reading: 'looks_not_fixed'))
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[spec reading], 'walk' => 'not_needed' }, combine(spec: 'not_fixed', reading: 'looks_fixed'))
  end

  def test_a_reading_against_the_walk_is_a_conflict
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[walk reading], 'walk' => 'fixed' }, combine(walk: 'fixed', reading: 'looks_not_fixed'))
    assert_equal({ 'verdict' => 'conflict', 'decided_by' => %w[walk reading], 'walk' => 'not_fixed' }, combine(spec: 'cant_tell', walk: 'not_fixed', reading: 'looks_fixed'))
  end

  def test_a_reading_that_agrees_or_is_unsure_does_not_change_the_decider
    assert_equal ['fixed', ['spec']], combine(spec: 'fixed', reading: 'looks_fixed').values_at('verdict', 'decided_by')
    assert_equal ['not_fixed', ['walk']], combine(walk: 'not_fixed', reading: 'cant_tell').values_at('verdict', 'decided_by')
  end

  def test_a_reading_alone_is_looks_fixed_or_looks_not_fixed
    assert_equal({ 'verdict' => 'looks_fixed', 'decided_by' => ['reading'], 'walk' => 'none' }, combine(reading: 'looks_fixed'))
    assert_equal({ 'verdict' => 'looks_not_fixed', 'decided_by' => ['reading'], 'walk' => 'none' }, combine(reading: 'looks_not_fixed'))
  end

  def test_a_reading_alone_never_says_fixed
    %w[looks_fixed looks_not_fixed cant_tell].each do |reading|
      refute_includes %w[fixed not_fixed], combine(spec: 'cant_tell', walk: 'cant_tell', reading:)['verdict']
    end
  end

  def test_nothing_decisive_and_an_unsure_reading_is_cant_tell
    assert_equal({ 'verdict' => 'cant_tell', 'decided_by' => [], 'walk' => 'none' }, combine)
    assert_equal({ 'verdict' => 'cant_tell', 'decided_by' => [], 'walk' => 'cant_tell' }, combine(spec: 'cant_tell', walk: 'cant_tell'))
  end

  def test_a_finding_without_a_behaviour_claim_is_checked_in_the_diff_whatever_the_rungs_say
    assert_equal({ 'verdict' => 'checked_in_diff', 'decided_by' => ['reading'], 'walk' => 'none' }, combine(reading: 'checked_in_diff', behavior_claim: false))
    assert_equal 'checked_in_diff', combine(spec: 'not_fixed', walk: 'fixed', reading: 'checked_in_diff', behavior_claim: false)['verdict']
  end

  def test_the_walk_is_not_needed_only_when_the_spec_decided_and_the_walk_is_none
    assert_equal 'not_needed', combine(spec: 'fixed')['walk']
    assert_equal 'none', combine(spec: 'cant_tell')['walk']
    assert_equal 'none', combine(spec: 'none')['walk']
    assert_equal 'cant_tell', combine(spec: 'fixed', walk: 'cant_tell')['walk']
    assert_equal 'fixed', combine(spec: 'fixed', walk: 'fixed')['walk']
  end

  def test_a_conflict_is_never_turned_into_fixed
    spec = %w[fixed partly not_fixed cant_tell none]
    walk = %w[fixed not_fixed cant_tell none]
    reading = %w[looks_fixed looks_not_fixed cant_tell]
    spec.product(walk, reading).each do |s, w, r|
      out = combine(spec: s, walk: w, reading: r)
      next unless out['decided_by'].size == 2

      assert_equal 'conflict', out['verdict'], [s, w, r].inspect
    end
    assert_equal 'conflict', combine(spec: 'fixed', walk: 'not_fixed', reading: 'looks_fixed')['verdict']
    assert_equal 'conflict', combine(spec: 'not_fixed', walk: 'fixed', reading: 'looks_not_fixed')['verdict']
  end

  def test_the_verdict_is_fixed_only_when_the_spec_or_the_walk_says_so
    spec = %w[fixed partly not_fixed cant_tell none]
    walk = %w[fixed not_fixed cant_tell none]
    %w[looks_fixed looks_not_fixed cant_tell].each do |r|
      spec.product(walk).each do |s, w|
        next unless combine(spec: s, walk: w, reading: r)['verdict'] == 'fixed'

        assert_includes [s, w], 'fixed'
      end
    end
  end

  def test_a_finding_without_a_behaviour_claim_read_as_not_fixed_stays_not_fixed
    assert_equal({ 'verdict' => 'looks_not_fixed', 'decided_by' => ['reading'], 'walk' => 'none' }, combine(reading: 'looks_not_fixed', behavior_claim: false))
    assert_equal 'looks_not_fixed', combine(spec: 'fixed', walk: 'fixed', reading: 'looks_not_fixed', behavior_claim: false)['verdict']
  end

  def test_a_behaviour_claim_with_a_diff_check_reading_is_invalid
    assert_raises(ArgumentError) { combine(reading: 'checked_in_diff') }
    assert_raises(ArgumentError) { combine(spec: 'fixed', reading: 'checked_in_diff') }
  end
end
