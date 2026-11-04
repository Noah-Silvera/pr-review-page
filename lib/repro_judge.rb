require 'json'

module GenerateReviewArtifact
  module ReproJudge
    FAILURES = %w[RSpec::Expectations::ExpectationNotMetError RSpec::Expectations::MultipleExpectationsNotMetError
                  RSpec::Mocks::MockExpectationError Capybara::ElementNotFound].freeze
    OUTCOME = { 'passed' => 'pass', 'failed' => 'fail' }.freeze
    OPPOSITE = { 'pass' => 'fail', 'fail' => 'pass' }.freeze

    module_function

    def classify(classifier, exit_code, json_out)
      classifier == 'rspec' ? rspec(json_out) : exit_status(exit_code)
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
