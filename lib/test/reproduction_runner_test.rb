require 'minitest/autorun'
require_relative '../reproduction'
require_relative '../store'
require 'json'
require 'tmpdir'
require 'fileutils'

class ReproductionRunnerTest < Minitest::Test
  Reproduction = GenerateReviewArtifact::Reproduction
  SUBJECT = 'a' * 40
  PARENT = 'b' * 40
  HEAD = 'c' * 40

  def run_doc(status, commit, **extra)
    { 'rev' => commit, 'commit' => commit, 'status' => status, 'examples' => 1, 'failures' => [], 'json' => '/state/runs/x.json', 'exit' => 0, 'tail' => '' }
      .merge(extra.transform_keys(&:to_s))
  end

  def reproduced
    failure = { 'description' => 'cart charges once', 'class' => 'ExpectationNotMet', 'message' => '  expected 1, got 2 ' }
    subject = run_doc('failed', SUBJECT, failures: [failure], tail: '1 example, 1 failure')
    { 'finding' => 'f1', 'pr' => 7, 'pr_head' => HEAD, 'on' => 'change', 'subject' => SUBJECT, 'commit_x' => SUBJECT, 'base' => nil,
      'change_id' => 'zzzz', 'commit_id' => nil, 'spec_paths' => ['spec/requests/cart_spec.rb'], 'spec_text' => "it 'charges once'\n",
      'level' => 'request', 'verdict' => 'reproduced', 'expect' => { 'subject' => 'fail', 'parent' => 'any' },
      'runs' => { 'subject' => subject, 'parent' => run_doc('passed', PARENT), 'head' => run_doc('failed', HEAD), 'x' => subject },
      'display_command' => 'bin/rspec spec/requests/cart_spec.rb', 'runner' => 'command', 'at' => '2026-11-27T20:53:27Z' }
  end

  def test_a_reproduced_record_becomes_a_valid_reproduction_with_its_runs_in_order
    entry = Reproduction.from_runner(reproduced)

    assert_empty Reproduction.entry_problems(entry, 'r')
    assert_equal %w[runner spec/requests/cart_spec.rb reproduced bin/rspec\ spec/requests/cart_spec.rb], entry.values_at('name', 'title', 'verdict', 'command')
    assert_equal [{ 'path' => 'spec/requests/cart_spec.rb', 'text' => "it 'charges once'\n" }], entry['files']
    assert_equal HEAD, entry['head']
    assert_equal [['the commit under test', SUBJECT, 'pass', 'fail'], ['its parent', PARENT, nil, 'pass'], ['the PR head', HEAD, nil, 'fail']],
                 entry['runs'].map { it.values_at('label', 'commit', 'expected', 'result') }
    assert_equal ['expected 1, got 2', '1 example, 1 failure'], entry['runs'].first.values_at('note', 'log')
  end

  def test_the_runner_object_keeps_what_only_the_runner_needs_without_local_paths_or_moved_text
    runner = Reproduction.from_runner(reproduced)['runner']

    assert_equal %w[zzzz request change], runner.values_at('change_id', 'level', 'on')
    assert_equal({ 'subject' => 'fail', 'parent' => 'any' }, runner['expect'])
    assert_equal %w[head parent subject x], runner['runs'].keys.sort
    refute runner['runs'].values.any? { it.key?('json') || it.key?('tail') }
    assert_empty runner.keys & %w[finding verdict reason spec_text display_command at]
  end

  def test_a_published_record_links_each_published_commit_and_takes_its_title
    record = reproduced.merge('published' => [{ 'sha' => 'd' * 40, 'branch' => 'me/repro/7/f1-1', 'title' => 'Cart charges twice', 'files' => [] }])
    entry = Reproduction.from_runner(record, repo: 'acme/shop')

    assert_equal 'Cart charges twice', entry['title']
    assert_equal [{ 'label' => 'Published on me/repro/7/f1-1', 'url' => "https://github.com/acme/shop/commit/#{'d' * 40}" }], entry['links']
    assert_equal record['published'], entry['runner']['published']
    assert_nil Reproduction.from_runner(record)['links']
  end

  def test_fix_checks_become_the_fix_map_that_fix_result_reads
    fix = { 'was' => { 'sha' => SUBJECT }, 'checks' => {
      HEAD => { 'result' => 'fixed', 'examples' => [], 'at' => '2026-12-07T15:45:18Z' },
      'e' * 40 => { 'result' => 'cant_tell', 'examples' => [], 'reason' => 'runner could not run', 'at' => '2026-11-26T19:28:11Z' },
      'f' * 40 => { 'result' => 'maybe' }
    } }
    entry = Reproduction.from_runner(reproduced, fix:)

    assert_equal({ HEAD => { 'result' => 'fixed', 'at' => '2026-12-07T15:45:18Z' },
                   'e' * 40 => { 'result' => 'cant_tell', 'at' => '2026-11-26T19:28:11Z', 'note' => 'runner could not run' } }, entry['fix'])
    assert_equal 'fixed', Reproduction.fix_result([entry], HEAD)
    assert_nil Reproduction.from_runner(reproduced, fix: { 'checks' => {} })['fix']
  end

  def test_a_skip_keeps_its_reason_and_has_no_runs
    entry = Reproduction.from_runner({ 'finding' => 'f6', 'verdict' => 'not_attempted', 'reason' => 'question about intended scope', 'at' => '2026-11-04T20:11:03Z' })

    assert_empty Reproduction.entry_problems(entry, 'r')
    assert_equal ['Not attempted by the runner', 'not_attempted', 'question about intended scope'], entry.values_at('title', 'verdict', 'reason')
    refute entry.key?('runs')
    assert_equal({}, entry['runner'])
  end

  def test_a_record_that_could_not_check_takes_the_reason_of_its_runs
    runs = { 'subject' => { 'status' => 'error', 'reason' => 'runner could not run', 'commit' => SUBJECT }, 'head' => run_doc('passed', HEAD) }
    entry = Reproduction.from_runner(reproduced.merge('verdict' => 'could_not_check', 'runs' => runs))

    assert_empty Reproduction.entry_problems(entry, 'r')
    assert_equal 'runner could not run', entry['reason']
    assert_equal [%w[error runner\ could\ not\ run], ['pass', nil]], entry['runs'].map { it.values_at('result', 'note') }
  end

  def test_a_removal_record_labels_its_runs_and_leaves_expected_to_the_runner_object
    runs = { 'subject' => run_doc('passed', SUBJECT), 'unchanged' => run_doc('passed', SUBJECT), 'sensitive' => run_doc('failed', SUBJECT) }
    record = reproduced.merge('mode_kind' => 'removal', 'sensitivity' => 'shown', 'runs' => runs, 'expect' => { 'subject' => 'pass', 'unchanged' => 'pass', 'sensitive' => 'fail' })
    entry = Reproduction.from_runner(record)

    assert_empty Reproduction.entry_problems(entry, 'r')
    assert_equal ['with the code removed', 'with the code kept', 'with the mechanism removed too'], entry['runs'].map { it['label'] }
    assert(entry['runs'].none? { it.key?('expected') })
    assert_equal %w[removal shown], entry['runner'].values_at('mode_kind', 'sensitivity')
  end

  def test_the_runner_record_of_a_doc_gives_back_the_record_the_card_and_sync_read
    doc = Reproduction.runner_doc('f1', reproduced, repo: 'acme/shop', at: 'then')
    record = Reproduction.runner_record(doc)

    assert_equal reproduced.except('runs', 'at').merge('at' => 'then'), record.except('runs')
    assert_equal reproduced['runs'].transform_values { it.except('json', 'tail') }, record['runs']
    assert_nil Reproduction.runner_record(doc.merge('name' => 'walk'))
  end

  def test_the_sync_store_reads_a_runner_doc_as_the_finding_s_repro_record
    Dir.mktmpdir do |dir|
      { 'review/meta' => { 'pr' => {} }, 'repro/f2' => { 'finding' => 'f2', 'verdict' => 'not_attempted', 'reason' => 'old' },
        'reproduction/f1-runner' => Reproduction.runner_doc('f1', reproduced, repo: 'acme/shop') }.each do |path, data|
        FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
        File.write(File.join(dir, "#{path}.json"), JSON.generate(data))
      end
      store = GenerateReviewArtifact::Store.load(dir)

      assert_equal %w[f1], store.repro.keys
      assert_equal 'reproduced', store.repro['f1']['verdict']
      assert_equal %w[f1], store.runner_docs.keys
      assert_equal %w[runner], store.reproductions['f1'].map { it['name'] }
    end
  end

  def test_the_format_refuses_a_runner_that_is_not_an_object
    entry = Reproduction.from_runner(reproduced).merge('runner' => 'command')

    assert_equal ['r.runner must be an object', "r.name runner is the built-in runner's; give the reproduction another name"], Reproduction.entry_problems(entry, 'r')
    assert_equal ["r.name runner is the built-in runner's; give the reproduction another name"], Reproduction.entry_problems(entry.except('runner'), 'r')
  end
end
