require 'minitest/autorun'
require 'json'
require 'tmpdir'
require_relative '../run_file'

class RunFileTest < Minitest::Test
  SPEC = 'spec/components/header_spec.rb'.freeze
  SPEC_TEXT = (["require 'rails_helper'"] + Array.new(17) { |i| "# line #{i + 2}" } +
               ["    expect(page).to have_css('a.x')"]).join("\n")
  SUBJECT = 'ff92bf3f22e1f4395298400586122c4b6bd1d348'.freeze
  BACKTRACE = ["./#{SPEC}:19:in 'block (2 levels) in <top (required)>'",
               './spec/rails_helper.rb:101:in \'block (2 levels) in <top (required)>\'',
               "/usr/local/bundle/gems/vcr-6.4.1/lib/vcr.rb:274:in 'VCR#turned_off'",
               "/app/app/components/header_component.rb:12:in 'HeaderComponent#call'"].freeze

  def rspec(status: 'failed', message: 'expected to find css "a.x" but there were no matches', cls: 'RSpec::Expectations::ExpectationNotMetError')
    example = { 'full_description' => 'Header links a single section', 'status' => status,
                'file_path' => "./#{SPEC}", 'line_number' => 6 }
    example['exception'] = { 'class' => cls, 'message' => message, 'backtrace' => BACKTRACE } unless status == 'passed'
    failures = status == 'passed' ? 0 : 1
    { 'examples' => [example],
      'summary' => { 'duration' => 11.304, 'example_count' => 1, 'failure_count' => failures,
                     'errors_outside_of_examples_count' => 0 },
      'summary_line' => "1 example, #{failures} failure#{'s' unless failures == 1}" }
  end

  def render(run_status: 'failed', label: 'subject', json: rspec, expect: { 'subject' => 'fail', 'parent' => 'any' }, repo_url: nil, run: {})
    Dir.mktmpdir do |dir|
      path = File.join(dir, "#{label}.json")
      File.write(path, JSON.generate(json)) if json
      record = { 'spec_paths' => [SPEC], 'spec_text' => SPEC_TEXT, 'expect' => expect,
                 'runs' => { label => { 'rev' => 'x', 'commit' => SUBJECT, 'status' => run_status,
                                        'json' => json && path }.merge(run) } }
      GenerateReviewArtifact::RunFile.new(record, label, repo_url: repo_url).to_s
    end
  end

  def test_a_failed_run_leads_with_its_result_and_label
    assert_match(/\A# 🔴 Failed · affected commit$/, render)
  end

  def test_the_failing_spec_line_is_quoted_in_a_ruby_fence
    assert_includes render, "```ruby\nexpect(page).to have_css('a.x')\n```"
  end

  def test_the_failure_message_is_a_red_diff_line
    assert_includes render, "```diff\n- expected to find css \"a.x\" but there were no matches\n```"
  end

  def test_the_failing_line_links_into_the_spec_beside_it
    assert_includes render, "[`header_spec.rb:19`](../#{SPEC}#L19)"
  end

  def test_the_backtrace_keeps_only_app_and_spec_frames_without_container_prefixes
    out = render
    assert_includes out, "#{SPEC}:19:in"
    assert_includes out, 'app/components/header_component.rb:12:in'
    refute_includes out, '/usr/local/bundle'
    refute_includes out, '/app/'
    refute_match(%r{^\./spec}, out)
  end

  def test_the_summary_is_rebuilt_from_the_json_with_the_repos_own_command
    assert_includes render, "```console\n$ bin/rspec #{SPEC}\n1 example, 1 failure\nFinished in 11.3 seconds\n```"
  end

  def test_the_expected_row_says_whether_the_run_matched
    assert_includes render, '| Expected | fail · matched |'
    assert_includes render(run_status: 'passed', json: rspec(status: 'passed')), '| Expected | fail · did not match |'
  end

  def test_a_run_with_no_expectation_says_so
    assert_includes render(label: 'head', expect: { 'subject' => 'fail' }), '| Expected | not judged |'
  end

  def test_a_passed_run_lists_its_examples_as_green_diff_lines
    out = render(run_status: 'passed', label: 'parent', json: rspec(status: 'passed'))
    assert_match(/\A# 🟢 Passed · parent of affected commit$/, out)
    assert_includes out, "```diff\n+ Header links a single section\n```"
  end

  def test_an_error_run_shows_the_exception_class
    out = render(run_status: 'error', json: rspec(cls: 'NoMethodError', message: "undefined method 'menu_items='"))
    assert_match(/\A# ⚪ Error · affected commit$/, out)
    assert_includes out, "- NoMethodError: undefined method 'menu_items='"
  end

  def test_an_error_run_without_rspec_json_shows_only_its_reason
    out = render(run_status: 'error', json: nil, run: { 'reason' => 'no examples ran' })
    assert_includes out, '| Reason | no examples ran |'
    refute_includes out, '```console'
  end

  def test_the_commit_is_linked_only_when_a_repo_url_is_given
    assert_includes render, '| Ran at | `ff92bf3f22` |'
    assert_includes render(repo_url: 'https://github.com/acme/shop'),
                    "| Ran at | [`ff92bf3f22`](https://github.com/acme/shop/commit/#{SUBJECT}) |"
  end

  def removal_record(label)
    { 'spec_paths' => [SPEC], 'spec_text' => SPEC_TEXT, 'mode_kind' => 'removal', 'expect' => {},
      'removal' => { 'patch' => "diff --git a/app/a.rb b/app/a.rb\n-x\n", 'paths' => %w[app/a.rb app/b.rb] },
      'breaks' => { 'title' => 'Break the touch', 'patch' => "diff --git a/app/c.rb b/app/c.rb\n-y\n" },
      'runs' => { label => { 'rev' => 'x', 'commit' => SUBJECT, 'status' => 'passed' } } }
  end

  def removal_render(label) = GenerateReviewArtifact::RunFile.new(removal_record(label), label).to_s

  def test_a_removal_records_runs_are_named_for_what_was_done_to_the_code
    assert_match(/\A# 🟢 Passed · affected commit, code removed$/, removal_render('subject'))
    assert_match(/\A# 🟢 Passed · affected commit, as it is$/, removal_render('unchanged'))
    assert_match(/\A# 🟢 Passed · affected commit, code removed and mechanism broken$/, removal_render('sensitive'))
    assert_match(/\A# 🟢 Passed · tip of PR, code removed$/, removal_render('head'))
  end

  def test_a_removal_subject_run_shows_what_was_removed
    assert_includes removal_render('subject'), "## What was removed\n\n```diff\ndiff --git a/app/a.rb b/app/a.rb\n-x\n```"
  end

  def test_the_unchanged_run_says_how_to_put_the_code_back_without_a_pr_reference
    out = removal_render('unchanged')
    assert_includes out, "$ git checkout HEAD~2 -- app/a.rb app/b.rb\n$ bin/rspec #{SPEC}"
    refute_match(/#\d/, out)
  end

  def test_the_sensitive_run_shows_the_breaks_patch_that_is_not_on_the_branch
    out = removal_render('sensitive')
    assert_includes out, 'Break the touch'
    assert_includes out, "```diff\ndiff --git a/app/c.rb b/app/c.rb\n-y\n```"
    assert_includes out, 'not on the branch'
  end

  def test_an_ordinary_record_keeps_its_names_and_gains_no_removal_section
    out = render
    assert_match(/\A# 🔴 Failed · affected commit$/, out)
    refute_includes out, 'What was removed'
  end
end
