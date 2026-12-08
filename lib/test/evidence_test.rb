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

  def test_a_reproduction_that_ran_counts_whatever_its_verdict
    refute Evidence.missing?(finding, nil, [{ 'verdict' => 'not_attempted', 'reason' => 'x' }, { 'verdict' => 'not_reproduced' }])
    refute Evidence.missing?(finding, nil, [{ 'verdict' => 'reproduced' }])
  end

  def test_reproductions_that_did_not_run_do_not_count
    assert Evidence.missing?(finding, nil, [{ 'verdict' => 'could_not_check', 'reason' => 'no database' }])
    assert Evidence.missing?(finding, nil, nil)
  end

  def test_reproductions_are_grouped_by_their_finding
    records = { 'f1-a' => { 'finding' => 'f1', 'name' => 'a' }, 'f2-a' => { 'finding' => 'f2', 'name' => 'a' }, 'f1-b' => { 'finding' => 'f1', 'name' => 'b' } }

    assert_equal({ 'f1' => %w[a b], 'f2' => %w[a] }, Evidence.by_finding(records).transform_values { |list| list.map { it['name'] } })
  end

  def test_a_record_that_is_not_a_hash_counts_as_none
    assert Evidence.missing?(finding, 'reproduced')
  end

  def test_reason_without_a_record
    assert_equal 'claims behaviour: add reproduction steps or a reproduction that runs', Evidence.reason(nil)
  end

  def test_reason_for_a_skipped_repro_gives_why
    assert_includes Evidence.reason({ 'verdict' => 'not_attempted', 'reason' => 'needs production data' }), 'the repro was skipped: needs production data'
  end

  def test_reason_for_a_repro_that_could_not_run
    assert_includes Evidence.reason({ 'verdict' => 'could_not_check' }), 'the reproduction could not run'
  end

  APP = { 'url' => 'https://qa-pr-7.example.com/', 'environment' => 'qa-pr-7', 'sha' => 'c1', 'checked' => true }.freeze
  NO_APP = { 'url' => nil, 'sha' => 'c1', 'checked' => true, 'reason' => 'GitHub records no deployment for this PR' }.freeze
  REPRODUCED = { 'verdict' => 'reproduced' }.freeze
  LINKED = '1. Open https://qa-pr-7.example.com/configure/widget16'.freeze

  def problem(steps: '', repro: nil, app: APP, **data) = Evidence.steps_problem(finding(reproduction_steps: steps, **data), repro, app)

  def test_steps_that_link_the_review_app_are_fine
    assert_nil problem(steps: LINKED)
  end

  def test_a_finding_without_steps_and_without_a_reproduced_spec_is_not_flagged
    assert_nil problem
    assert_nil problem(repro: { 'verdict' => 'not_reproduced' })
    assert_nil problem(steps: ' ', repro: { 'verdict' => 'not_attempted', 'reason' => 'x' })
  end

  def test_a_reproduced_finding_without_steps_asks_for_steps_on_the_review_app
    assert_equal({ 'reason' => 'reproduced with no steps: add manual steps on the review app https://qa-pr-7.example.com/', 'fixable' => true }, problem(repro: REPRODUCED))
  end

  def test_a_reproduced_finding_without_steps_and_without_a_review_app_says_why_none_was_found
    assert_equal({ 'reason' => 'reproduced with no steps: add manual steps on the review app (none found: GitHub records no deployment for this PR; say so in the steps)', 'fixable' => true },
                 problem(repro: REPRODUCED, app: NO_APP))
  end

  def test_a_reproduced_finding_without_steps_on_a_page_without_a_lookup_is_fixable
    assert_equal true, problem(repro: REPRODUCED, app: nil)['fixable']
  end

  def test_steps_with_credentials_in_a_url_are_flagged
    assert_equal({ 'reason' => 'steps put credentials in a URL; never write them', 'fixable' => true },
                 problem(steps: '1. Open https://user:secret@qa-pr-7.example.com/configure/widget16'))
  end

  def test_a_page_built_before_the_lookup_cannot_be_judged
    assert_equal({ 'reason' => 'review app not looked up: rebuild the review data', 'fixable' => false }, problem(steps: LINKED, app: nil))
  end

  def test_steps_for_a_pr_without_a_review_app_are_flagged_for_the_reviewer_only
    assert_equal({ 'reason' => 'no review app for the PR head (GitHub records no deployment for this PR): the steps must say so; flagged for the reviewer', 'fixable' => false },
                 problem(steps: '1. Open the configurator', app: NO_APP))
  end

  def test_steps_that_do_not_link_the_review_app_are_flagged
    assert_equal({ 'reason' => 'steps do not link the review app https://qa-pr-7.example.com/', 'fixable' => true }, problem(steps: '1. Open https://other.example.com/configure/widget16'))
    assert_equal true, problem(steps: '1. Open the configurator')['fixable']
  end

  def test_the_review_app_origin_keeps_its_port
    app = APP.merge('url' => 'http://localhost:3000/')

    assert_nil problem(steps: '1. Open http://localhost:3000/cart', app:)
    assert problem(steps: '1. Open http://localhost/cart', app:)
  end

  def test_dropped_and_other_sources_are_never_flagged
    assert_nil problem(steps: '1. Do it', decision: 'dropped')
    assert_nil problem(repro: REPRODUCED, source: 'github')
  end

  def test_the_rule_is_off_only_when_the_page_recorded_it_off
    assert Evidence.rule_on?({ 'reproductions' => true })
    assert Evidence.rule_on?({ 'review_app' => nil })
    assert Evidence.rule_on?(nil)
    refute Evidence.rule_on?({ 'reproductions' => false })
  end
end
