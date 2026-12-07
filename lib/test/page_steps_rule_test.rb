require 'minitest/autorun'
require_relative '../evidence'

class PageStepsRuleTest < Minitest::Test
  Evidence = GenerateReviewArtifact::Evidence
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def test_the_page_carries_every_reason_the_ruby_rule_gives
    [Evidence::SPEC_ONLY, Evidence::CREDENTIALS, Evidence::NOT_LOOKED_UP, Evidence::NO_APP, Evidence::NOT_LINKED].each do |reason|
      assert_includes PAGE, reason
    end
  end

  def test_the_page_applies_the_rule_only_when_the_page_did_not_record_it_off
    assert_includes PAGE, "const ruleOn = () => S.meta?.pr?.reproductions !== false;"
    assert_includes PAGE, "const incomplete = (f) => ruleOn() && "
    assert_includes PAGE, "  if (!ruleOn() || f.source !== 'claude'"
  end

  def test_the_page_builds_the_steps_request_from_the_review_app
    assert_includes PAGE, 'function stepsAsk()'
    assert_includes PAGE, 'function stepsProblem(f)'
    refute_includes PAGE, 'STEPS_ASK'
  end
end
