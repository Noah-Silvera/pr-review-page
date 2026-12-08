require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../repro_judge'

class ReproJudgeTest < Minitest::Test
  J = GenerateReviewArtifact::ReproJudge
  NOT_MET = 'RSpec::Expectations::ExpectationNotMetError'.freeze

  def setup = @dir = Dir.mktmpdir

  def teardown = FileUtils.rm_rf(@dir)

  def rspec_json(examples: [], count: nil, outside: 0)
    path = File.join(@dir, "r#{rand(1_000_000)}.json")
    File.write(path, JSON.generate('examples' => examples, 'summary' => { 'example_count' => count || examples.size, 'errors_outside_of_examples_count' => outside }))
    path
  end

  def example(status, klass = nil, message = 'm')
    { 'full_description' => 'it works', 'status' => status, 'exception' => klass && { 'class' => klass, 'message' => message } }
  end

  def run_of(status) = { 'status' => status }

  def junit_xml(body, errors: 0)
    path = File.join(@dir, "j#{rand(1_000_000)}.xml")
    File.write(path, %(<?xml version="1.0"?>\n<testsuites><testsuite name="s" errors="#{errors}">#{body}</testsuite></testsuites>))
    path
  end

  def test_junit_with_every_case_passing_is_passed
    result = J.classify('junit', 1, nil, report: junit_xml('<testcase classname="cart" name="a"/><testcase classname="cart" name="b"/>'))

    assert_equal ['passed', 2, []], result.values_at('status', 'examples', 'failures')
  end

  def test_junit_failure_is_failed_with_each_failing_case_listed
    body = %(<testcase classname="cart" name="charges once"><failure type="AssertionError" message="#{'x' * 700}">trace</failure></testcase>) +
           '<testcase classname="cart" name="totals"/><testcase name="later"><skipped/></testcase><testcase name="bare"><failure>only text</failure></testcase>'
    result = J.classify('junit', 0, nil, report: junit_xml(body))

    assert_equal ['failed', 3], result.values_at('status', 'examples')
    assert_equal [{ 'description' => 'cart charges once', 'class' => 'AssertionError', 'message' => 'x' * 600 },
                  { 'description' => 'bare', 'class' => nil, 'message' => 'only text' }], result['failures']
  end

  def test_junit_error_element_is_a_crash_naming_the_case
    body = '<testcase classname="cart" name="a"><failure/></testcase><testcase classname="cart" name="b"><error type="NoMethodError"/></testcase>'
    result = J.classify('junit', 1, nil, report: junit_xml(body, errors: 1))

    assert_equal ['error', '1 test case(s) errored: cart b'], result.values_at('status', 'reason')
  end

  def test_junit_errors_outside_of_test_cases_are_a_crash
    result = J.classify('junit', 1, nil, report: junit_xml('<testcase name="a"/>', errors: 2))

    assert_equal ['error', '2 error(s) outside of test cases'], result.values_at('status', 'reason')
  end

  def test_junit_with_no_case_run_missing_or_unparsable_is_an_error
    assert_equal 'no test cases ran', J.classify('junit', 0, nil, report: junit_xml('<testcase name="a"><skipped/></testcase>'))['reason']
    assert_equal 'JUnit report missing', J.classify('junit', 0, nil, report: File.join(@dir, 'none.xml'))['reason']
    assert_equal 'JUnit report missing', J.classify('junit', 0, nil)['reason']
    File.write(File.join(@dir, 'bad.xml'), '<testsuite><testcase')
    assert_equal 'JUnit report unparsable', J.classify('junit', 0, nil, report: File.join(@dir, 'bad.xml'))['reason']
  end

  def test_junit_failures_let_a_fix_be_partly_fixed
    was = J.classify('junit', 1, nil, report: junit_xml('<testcase name="a"><failure/></testcase><testcase name="b"><failure/></testcase>'))
    now = J.classify('junit', 1, nil, report: junit_xml('<testcase name="a"/><testcase name="b"><failure/></testcase>'))

    assert_equal 'partly', J.fix(was:, now:)['result']
  end

  def test_exit_code_zero_is_passed
    assert_equal 'passed', J.classify('exit_code', 0, nil)['status']
  end

  def test_exit_code_one_is_failed
    assert_equal 'failed', J.classify('exit_code', 1, nil)['status']
  end

  def test_other_exit_codes_are_errors_with_a_reason
    result = J.classify('exit_code', 2, nil)

    assert_equal 'error', result['status']
    assert_equal 'exit status 2', result['reason']
  end

  def test_rspec_with_all_examples_passing_is_passed
    assert_equal 'passed', J.classify('rspec', 0, rspec_json(examples: [example('passed')]))['status']
  end

  def test_rspec_expectation_failure_is_failed_with_the_failure_listed
    result = J.classify('rspec', 1, rspec_json(examples: [example('failed', NOT_MET, 'x' * 700)]))

    assert_equal 'failed', result['status']
    assert_equal [{ 'description' => 'it works', 'class' => NOT_MET, 'message' => 'x' * 600 }], result['failures']
    assert_equal 1, result['examples']
  end

  def test_rspec_failure_classes_that_count_as_failed
    ['RSpec::Expectations::MultipleExpectationsNotMetError', 'RSpec::Mocks::MockExpectationError', 'Capybara::ElementNotFound'].each do |klass|
      assert_equal 'failed', J.classify('rspec', 1, rspec_json(examples: [example('failed', klass)]))['status'], klass
    end
  end

  def test_rspec_other_exception_class_is_an_error_naming_the_class
    result = J.classify('rspec', 1, rspec_json(examples: [example('failed', NOT_MET), example('failed', 'NoMethodError')]))

    assert_equal 'error', result['status']
    assert_equal 'unexpected exception class: NoMethodError', result['reason']
  end

  def test_rspec_failure_without_a_class_is_unknown
    assert_equal 'unexpected exception class: unknown', J.classify('rspec', 1, rspec_json(examples: [example('failed')]))['reason']
  end

  def test_rspec_zero_examples_is_an_error
    assert_equal 'no examples ran', J.classify('rspec', 0, rspec_json)['reason']
  end

  def test_rspec_errors_outside_examples_win
    assert_equal '2 error(s) outside of examples', J.classify('rspec', 1, rspec_json(examples: [example('passed')], outside: 2))['reason']
  end

  def test_rspec_missing_and_unparsable_json_are_errors
    assert_equal 'rspec JSON missing', J.classify('rspec', 0, File.join(@dir, 'none.json'))['reason']
    broken = File.join(@dir, 'broken.json')
    File.write(broken, '{nope')

    assert_equal 'rspec JSON unparsable', J.classify('rspec', 0, broken)['reason']
  end

  def judge(runs, expect) = J.judge(runs, expect)

  def test_subject_matching_its_expectation_is_reproduced
    result = judge({ 'subject' => run_of('failed'), 'parent' => run_of('passed'), 'head' => nil }, { 'subject' => 'fail', 'parent' => 'any' })

    assert_equal({ 'verdict' => 'reproduced', 'control' => 'held', 'head_state' => nil, 'qualifier' => 'introduced' }, result)
  end

  def test_subject_not_matching_is_not_reproduced
    assert_equal 'not_reproduced', judge({ 'subject' => run_of('passed') }, { 'subject' => 'fail' })['verdict']
  end

  def test_unexpected_subject_error_is_could_not_check
    assert_equal 'could_not_check', judge({ 'subject' => run_of('error') }, { 'subject' => 'fail' })['verdict']
  end

  def test_expected_subject_error_is_reproduced
    assert_equal 'reproduced', judge({ 'subject' => run_of('error') }, { 'subject' => 'error' })['verdict']
  end

  def test_parent_failing_is_pre_existing_and_erroring_is_unknown
    assert_equal 'pre_existing', judge({ 'subject' => run_of('failed'), 'parent' => run_of('failed') }, { 'subject' => 'fail', 'parent' => 'any' })['qualifier']
    assert_equal 'unknown', judge({ 'subject' => run_of('failed'), 'parent' => run_of('error') }, { 'subject' => 'fail', 'parent' => 'any' })['qualifier']
  end

  def test_any_control_that_did_not_give_the_opposite_is_no_control
    result = judge({ 'subject' => run_of('failed'), 'parent' => run_of('failed') }, { 'subject' => 'fail', 'parent' => 'any' })

    assert_equal 'none', result['control']
  end

  def test_expected_opposite_control_held_broke_or_errored
    expect = { 'subject' => 'fail', 'parent' => 'pass' }

    assert_equal 'held', judge({ 'subject' => run_of('failed'), 'parent' => run_of('passed') }, expect)['control']
    assert_equal 'broke', judge({ 'subject' => run_of('failed'), 'parent' => run_of('failed') }, expect)['control']
    assert_equal 'errored', judge({ 'subject' => run_of('failed'), 'parent' => run_of('error') }, expect)['control']
  end

  def test_fix_shaped_repro_reads_as_reproduced_with_a_held_control
    result = judge({ 'subject' => run_of('passed'), 'parent' => run_of('failed'), 'head' => run_of('passed') }, { 'subject' => 'pass', 'parent' => 'fail' })

    assert_equal %w[reproduced held same], result.values_at('verdict', 'control', 'head_state')
  end

  def test_broke_wins_over_held_over_errored
    runs = { 'subject' => run_of('failed'), 'parent' => run_of('passed'), 'base' => run_of('failed') }

    assert_equal 'broke', judge(runs, { 'subject' => 'fail', 'parent' => 'pass', 'base' => 'pass' })['control']
    assert_equal 'held', judge(runs.merge('base' => run_of('error')), { 'subject' => 'fail', 'parent' => 'pass', 'base' => 'pass' })['control']
  end

  def test_head_state_same_changed_unknown
    expect = { 'subject' => 'fail' }

    assert_equal 'same', judge({ 'subject' => run_of('failed'), 'head' => run_of('failed') }, expect)['head_state']
    assert_equal 'changed', judge({ 'subject' => run_of('failed'), 'head' => run_of('passed') }, expect)['head_state']
    assert_equal 'unknown', judge({ 'subject' => run_of('failed'), 'head' => run_of('error') }, expect)['head_state']
    assert_equal 'unknown', judge({ 'subject' => run_of('error'), 'head' => run_of('passed') }, expect)['head_state']
  end

  def test_missing_run_counts_as_an_error
    assert_equal 'could_not_check', judge({}, { 'subject' => 'fail' })['verdict']
  end

  def removal(runs, expect = { 'subject' => 'pass', 'unchanged' => 'pass' }) = J.judge_removal(runs, expect)

  def test_removal_with_unchanged_holding_and_no_sensitive_run
    result = removal({ 'subject' => run_of('passed'), 'unchanged' => run_of('passed'), 'head' => run_of('passed') })

    assert_equal({ 'verdict' => 'reproduced', 'control' => nil, 'sanity' => 'held', 'sensitivity' => 'none', 'head_state' => 'same', 'qualifier' => 'unknown' }, result)
  end

  def test_removal_sanity_broke_and_errored
    assert_equal 'broke', removal({ 'subject' => run_of('passed'), 'unchanged' => run_of('failed') })['sanity']
    assert_equal 'errored', removal({ 'subject' => run_of('passed'), 'unchanged' => run_of('error') })['sanity']
  end

  def test_removal_without_an_unchanged_run_has_nil_sanity
    assert_nil removal({ 'subject' => run_of('passed') })['sanity']
  end

  def test_removal_sensitivity_shown_not_shown_errored
    expect = { 'subject' => 'pass', 'unchanged' => 'pass', 'sensitive' => 'fail' }
    base = { 'subject' => run_of('passed'), 'unchanged' => run_of('passed') }

    assert_equal 'shown', removal(base.merge('sensitive' => run_of('failed')), expect)['sensitivity']
    assert_equal 'not_shown', removal(base.merge('sensitive' => run_of('passed')), expect)['sensitivity']
    assert_equal 'errored', removal(base.merge('sensitive' => run_of('error')), expect)['sensitivity']
  end

  def test_removal_sensitivity_needs_the_subject_to_match
    expect = { 'subject' => 'pass', 'unchanged' => 'pass', 'sensitive' => 'fail' }
    runs = { 'subject' => run_of('failed'), 'unchanged' => run_of('passed'), 'sensitive' => run_of('failed') }

    result = removal(runs, expect)

    assert_equal %w[not_reproduced not_shown], result.values_at('verdict', 'sensitivity')
  end

  def test_removal_head_state_and_unexpected_error
    result = removal({ 'subject' => run_of('error'), 'head' => run_of('passed') })

    assert_equal %w[could_not_check unknown], result.values_at('verdict', 'head_state')
  end

  def failing(*names, klass: NOT_MET) = { 'status' => 'failed', 'failures' => names.map { { 'description' => it, 'class' => klass, 'message' => 'm' } } }

  def pairs(names, now) = names.map { { 'name' => it, 'was' => 'fail', 'now' => now[it] || 'pass' } }

  def test_fix_cases
    cases = {
      'fixed' => [failing('a', 'b'), run_of('passed'), { 'result' => 'fixed', 'examples' => pairs(%w[a b], {}) }],
      'partly' => [failing('a', 'b'), failing('b'), { 'result' => 'partly', 'examples' => pairs(%w[a b], 'b' => 'fail') }],
      'not_fixed' => [failing('a', 'b'), failing('b', 'a'), { 'result' => 'not_fixed', 'examples' => pairs(%w[a b], 'a' => 'fail', 'b' => 'fail') }],
      'new description' => [failing('a'), failing('a', 'c'), { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'fails differently now: c' }],
      'other class' => [failing('a'), failing('a', klass: 'Capybara::ElementNotFound'), { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'fails differently now: a' }],
      'now error' => [failing('a'), { 'status' => 'error', 'reason' => 'timed out after 1s' }, { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'timed out after 1s' }],
      'now missing' => [failing('a'), nil, { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'the run at the new head did not run' }],
      'was passed' => [run_of('passed'), run_of('passed'), { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'never failed where the bug was' }],
      'was error' => [run_of('error'), failing('a'), { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'never failed where the bug was' }]
    }

    cases.each { |name, (was, now, want)| assert_equal want, J.fix(was:, now:), name }
  end
end
