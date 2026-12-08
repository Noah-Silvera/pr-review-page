require 'json'
require 'rexml/document'

module GenerateReviewArtifact
  module ReproJudge
    FAILURES = %w[RSpec::Expectations::ExpectationNotMetError RSpec::Expectations::MultipleExpectationsNotMetError
                  RSpec::Mocks::MockExpectationError Capybara::ElementNotFound].freeze
    OUTCOME = { 'passed' => 'pass', 'failed' => 'fail' }.freeze
    OPPOSITE = { 'pass' => 'fail', 'fail' => 'pass' }.freeze

    module_function

    def classify(classifier, exit_code, json_out, report: nil)
      case classifier
      when 'rspec' then rspec(json_out)
      when 'junit' then junit(report)
      else exit_status(exit_code)
      end
    end

    def junit(path)
      return rspec_error('JUnit report missing') unless path && File.size?(path)

      doc = begin
        REXML::Document.new(File.read(path))
      rescue REXML::ParseException
        nil
      end
      return rspec_error('JUnit report unparsable') unless doc&.root

      cases = REXML::XPath.match(doc, '//testcase')
      errored = cases.select { it.elements['error'] }
      ran = cases.reject { it.elements['skipped'] }
      failed = ran.select { it.elements['failure'] } - errored
      suites = REXML::XPath.match(doc, '//testsuite').reject { it.elements['.//testsuite'] }
      outside = suites.sum { it.attributes['errors'].to_i } - errored.size
      verdict =
        if errored.any? then { 'status' => 'error', 'reason' => "#{errored.size} test case(s) errored: #{case_name(errored.first)}" }
        elsif outside.positive? then { 'status' => 'error', 'reason' => "#{outside} error(s) outside of test cases" }
        elsif ran.empty? then { 'status' => 'error', 'reason' => 'no test cases ran' }
        elsif failed.empty? then { 'status' => 'passed' }
        else { 'status' => 'failed' }
        end
      verdict.merge('examples' => ran.size, 'failures' => failed.map { junit_failure(it) })
    end

    def case_name(test_case) = [test_case.attributes['classname'], test_case.attributes['name']].compact.reject(&:empty?).join(' ')

    def junit_failure(test_case)
      failure = test_case.elements['failure']
      message = failure.attributes['message'] || failure.text
      { 'description' => case_name(test_case), 'class' => failure.attributes['type'], 'message' => message.to_s[0, 600] }
    end

    def exit_status(code)
      status = { 0 => 'passed', 1 => 'failed' }[code]
      { 'status' => status || 'error', 'examples' => 0, 'failures' => [] }.merge(status ? {} : { 'reason' => "exit status #{code}" })
    end

    def rspec(path)
      return rspec_error('rspec JSON missing') unless path && File.size?(path)

      data = begin
        JSON.parse(File.read(path))
      rescue JSON::ParserError
        nil
      end
      return rspec_error('rspec JSON unparsable') unless data.is_a?(Hash)

      summary = data['summary'].is_a?(Hash) ? data['summary'] : {}
      failed = (data['examples'].is_a?(Array) ? data['examples'] : []).select { it.is_a?(Hash) && it['status'] == 'failed' }
      examples = summary['example_count'] || 0
      outside = summary['errors_outside_of_examples_count'] || 0
      bad = failed.map { it.dig('exception', 'class') || 'unknown' }.reject { FAILURES.include?(it) }
      verdict =
        if outside.positive? then { 'status' => 'error', 'reason' => "#{outside} error(s) outside of examples" }
        elsif examples.zero? then { 'status' => 'error', 'reason' => 'no examples ran' }
        elsif failed.empty? then { 'status' => 'passed' }
        elsif bad.empty? then { 'status' => 'failed' }
        else { 'status' => 'error', 'reason' => "unexpected exception class: #{bad.first}" }
        end
      verdict.merge('examples' => examples, 'failures' => failed.map { failure(it) })
    end

    def failure(example)
      { 'description' => example['full_description'], 'class' => example.dig('exception', 'class'), 'message' => example.dig('exception', 'message').to_s[0, 600] }
    end

    def rspec_error(reason) = { 'status' => 'error', 'reason' => reason, 'examples' => 0, 'failures' => [] }

    def outcome(run) = OUTCOME[run && run['status']] || 'error'

    def judge(runs, expect)
      subject = outcome(runs['subject'])
      wanted = expect['subject']
      opposite = OPPOSITE[wanted]
      controls = runs.except('subject', 'head').compact.filter_map { |label, run| control(outcome(run), expect[label] || 'any', opposite) }
      { 'verdict' => verdict(subject, wanted),
        'control' => %w[broke held errored].find { controls.include?(it) } || 'none',
        'head_state' => head_state(runs, subject),
        'qualifier' => { 'passed' => 'introduced', 'failed' => 'pre_existing' }[runs.dig('parent', 'status')] || 'unknown' }
    end

    def control(got, expected, opposite)
      return nil unless opposite

      if expected == opposite then got == opposite ? 'held' : (got == 'error' ? 'errored' : 'broke')
      elsif expected == 'any' && got == opposite then 'held'
      end
    end

    def judge_removal(runs, expect)
      subject = outcome(runs['subject'])
      wanted = expect['subject']
      { 'verdict' => verdict(subject, wanted),
        'control' => nil,
        'sanity' => sanity(runs['unchanged'], wanted),
        'sensitivity' => sensitivity(runs['sensitive'], expect, subject, wanted),
        'head_state' => head_state(runs, subject),
        'qualifier' => 'unknown' }
    end

    def fix(was:, now:)
      return fix_answer('cant_tell', [], 'never failed where the bug was') unless was && was['status'] == 'failed'
      return fix_answer('cant_tell', [], now && now['reason'] || 'the run at the new head did not run') unless now && %w[passed failed].include?(now['status'])

      old = Array(was['failures'])
      return fix_answer('fixed', fix_examples(old, []), nil) if now['status'] == 'passed'

      current = Array(now['failures'])
      different = current.find { |failure| old.none? { it['description'] == failure['description'] && it['class'] == failure['class'] } }
      return fix_answer('cant_tell', [], "fails differently now: #{different['description']}") if different

      still = current.map { it['description'] }
      fix_answer(still.uniq.size < old.map { it['description'] }.uniq.size ? 'partly' : 'not_fixed', fix_examples(old, still), nil)
    end

    def fix_examples(old, still) = old.map { { 'name' => it['description'], 'was' => 'fail', 'now' => still.include?(it['description']) ? 'fail' : 'pass' } }

    def fix_answer(result, examples, reason) = { 'result' => result, 'examples' => examples, 'reason' => reason }.compact

    def verdict(subject, wanted)
      if subject == wanted then 'reproduced'
      elsif subject == 'error' then 'could_not_check'
      else 'not_reproduced'
      end
    end

    def head_state(runs, subject)
      return nil if runs['head'].nil?

      head = outcome(runs['head'])
      return 'unknown' if head == 'error' || subject == 'error'

      head == subject ? 'same' : 'changed'
    end

    def sanity(run, wanted)
      return nil if run.nil?

      got = outcome(run)
      return 'held' if got == wanted

      got == 'error' ? 'errored' : 'broke'
    end

    def sensitivity(run, expect, subject, wanted)
      return 'none' if run.nil?

      got = outcome(run)
      return 'errored' if got == 'error'

      got == (expect['sensitive'] || 'fail') && subject == wanted ? 'shown' : 'not_shown'
    end
  end
end
