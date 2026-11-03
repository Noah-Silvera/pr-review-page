require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../commands'
require_relative 'fake_site'

class ReproTest < Minitest::Test
  KEY = 'acme/shop/7'.freeze
  Commands = GenerateReviewArtifact::Commands

  def record(**overrides)
    { 'finding' => 'f1', 'pr' => 7, 'pr_head' => 'h1', 'commit_x' => 'c1', 'change_id' => 'abc', 'commit_id' => 'c1',
      'spec_paths' => ['spec/requests/foo_spec.rb'], 'spec_text' => 'it { expect(1).to eq 1 }', 'level' => 'request',
      'runs' => { 'x' => { 'status' => 'failed' }, 'parent' => { 'status' => 'passed' }, 'head' => nil },
      'verdict' => 'reproduced', 'qualifier' => 'introduced', 'at' => '2026-10-29T18:00:00Z' }.merge(overrides.transform_keys(&:to_s))
  end

  def site
    FakeSite.new.tap do |s|
      s.put_page(KEY, {})
      s.touch(KEY, 'findings/f1', { 'id' => 'f1' })
      s.touch(KEY, 'findings/f2', { 'id' => 'f2' })
    end
  end

  def run_repro(site, records = { 'f1' => record })
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'repro'))
      records.each { |name, data| File.write(File.join(dir, 'repro', "#{name}.json"), JSON.generate(data)) }
      out, = capture_io { Commands.repro(site, KEY, dir) }
      return out
    end
  end

  def test_a_record_is_written_to_the_repro_collection
    s = site
    out = run_repro(s)

    assert_equal record, s.doc(KEY, 'repro', 'f1')['data']
    assert_equal "repro/f1: reproduced (introduced, request)\nhttps://pages.fake/r/acme/shop/7/\n", out
  end

  def test_no_finding_doc_is_touched
    s = site
    run_repro(s)

    assert_equal [1, 1], %w[f1 f2].map { s.doc(KEY, 'findings', it)['version'] }
    assert_equal ['repro/f1'], s.writes.flatten.map { "#{it['collection']}/#{it['id']}" }
  end

  def test_running_again_overwrites_the_one_doc
    s = site
    run_repro(s)
    run_repro(s, 'f1' => record(verdict: 'not_reproduced', qualifier: 'unknown'))

    assert_equal 1, s.docs(KEY, 'repro').size
    assert_equal 2, s.doc(KEY, 'repro', 'f1')['version']
    assert_equal 'not_reproduced', s.doc(KEY, 'repro', 'f1')['data']['verdict']
  end

  def test_several_records_are_written_in_file_order
    s = site
    out = run_repro(s, 'f2' => record(finding: 'f2', level: 'unit'), 'f1' => record)

    assert_equal %w[repro/f1 repro/f2], s.writes.flatten.map { "#{it['collection']}/#{it['id']}" }
    assert_match(/repro\/f2: reproduced \(introduced, unit\)/, out)
  end

  def test_an_unknown_finding_is_refused_and_nothing_is_written
    s = site
    error = assert_raises(Commands::Refused) { run_repro(s, 'f1' => record, 'f9' => record(finding: 'f9')) }

    assert_equal 'f9: no such finding on acme/shop/7', error.message
    assert_empty s.writes
  end

  def test_a_bad_verdict_is_refused
    s = site
    error = assert_raises(Commands::Refused) { run_repro(s, 'f1' => record(verdict: 'maybe')) }

    assert_match(/f1: verdict "maybe" not in reproduced\|not_reproduced\|could_not_check\|not_attempted/, error.message)
    assert_empty s.writes
  end

  def skipped(**overrides)
    { 'finding' => 'f1', 'verdict' => 'not_attempted', 'reason' => 'attempt cap (6) reached', 'at' => '2026-10-29T18:00:00Z' }.merge(overrides.transform_keys(&:to_s))
  end

  def test_a_not_attempted_record_needs_only_a_reason
    s = site
    out = run_repro(s, 'f1' => skipped)

    assert_equal skipped, s.doc(KEY, 'repro', 'f1')['data']
    assert_equal "repro/f1: not_attempted (attempt cap (6) reached)\nhttps://pages.fake/r/acme/shop/7/\n", out
  end

  def test_a_not_attempted_record_without_a_reason_is_refused
    s = site
    error = assert_raises(Commands::Refused) { run_repro(s, 'f1' => skipped(reason: ' ')) }

    assert_equal 'f1: reason is required for not_attempted', error.message
    assert_empty s.writes
  end

  def test_other_bad_fields_are_all_reported
    s = site
    error = assert_raises(Commands::Refused) { run_repro(s, 'f1' => record(qualifier: 'x', level: 'y', spec_text: ' ', runs: []), 'f2' => record(finding: 'f2', runs: {})) }

    assert_equal %w[qualifier level spec_text runs], error.message.lines.first(4).map { it[/f1: (\w+)/, 1] }
    assert_match(/f2: runs must be an object with a subject or x run/, error.message)
    assert_empty s.writes
  end

  def new_shape(dir)
    json = File.join(dir, 'subject.json')
    File.write(json, JSON.generate('examples' => [{ 'full_description' => 'Foo fails', 'status' => 'failed',
                                                   'exception' => { 'class' => 'X', 'message' => 'boom', 'backtrace' => [] } }],
                                   'summary' => { 'duration' => 0.1 }, 'summary_line' => '1 example, 1 failure'))
    subject = { 'commit' => 'c1', 'status' => 'failed', 'json' => json }
    record(subject: 'c1', on: 'c1', expect: { 'subject' => 'fail', 'parent' => 'any' }, control: 'held', head_state: nil,
           runs: { 'subject' => subject, 'parent' => { 'commit' => 'c0', 'status' => 'passed' }, 'head' => nil })
  end

  def test_a_new_shape_record_carries_a_rendered_run_file_per_run
    Dir.mktmpdir do |dir|
      s = site
      run_repro(s, 'f1' => new_shape(dir))
      files = s.doc(KEY, 'repro', 'f1')['data']['run_files']

      assert_equal %w[subject parent], files.keys
      assert_match(/\A# 🔴 Failed · affected commit\n/, files['subject'])
      assert_includes files['subject'], '[`c1`](https://github.com/acme/shop/commit/c1)'
      assert_match(/\A# 🟢 Passed · parent of affected commit\n/, files['parent'])
    end
  end

  def test_an_old_record_gets_no_run_files
    s = site
    run_repro(s)

    refute s.doc(KEY, 'repro', 'f1')['data'].key?('run_files')
  end

  def test_a_finding_that_differs_from_the_file_name_is_refused
    s = site
    error = assert_raises(Commands::Refused) { run_repro(s, 'f1' => record(finding: 'f2')) }

    assert_match(/f1: finding "f2" must equal the file name/, error.message)
    assert_empty s.writes
  end

  def test_a_version_conflict_is_retried
    s = site
    s.touch(KEY, 'repro/f1', { 'old' => true })
    s.before_write = -> { s.touch(KEY, 'repro/f1', { 'newer' => true }) }
    run_repro(s)

    assert_equal [1, 2], s.writes.map { it.first['if_version'] }
    assert_equal [record, 3], s.doc(KEY, 'repro', 'f1').values_at('data', 'version')
  end

  def test_a_doc_that_keeps_changing_is_given_up_on
    s = site
    rearm = -> { s.touch(KEY, 'repro/f1', { 'n' => s.version(KEY, 'repro/f1') }); s.before_write = rearm }
    s.before_write = rearm
    error = assert_raises(Commands::Refused) { run_repro(s) }

    assert_equal 'repro/f1 kept changing (3 tries); run it again', error.message
    assert_equal 3, s.writes.size
  end

  def test_an_empty_directory_is_refused
    Dir.mktmpdir do |dir|
      error = assert_raises(Commands::Refused) { Commands.repro(site, KEY, dir) }
      assert_equal "no repro records in #{dir}/repro", error.message

      FileUtils.mkdir_p(File.join(dir, 'repro'))
      assert_raises(Commands::Refused) { Commands.repro(site, KEY, dir) }
    end
  end
end
