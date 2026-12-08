require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'fileutils'
require 'stringio'
require_relative '../repro_migrate'
require_relative '../repro_command'
require_relative 'fake_site'

class ReproMigrateTest < Minitest::Test
  Migrate = GenerateReviewArtifact::ReproMigrate
  Reproduction = GenerateReviewArtifact::Reproduction
  KEY = 'acme/shop/7'.freeze
  HEAD = 'c' * 40
  SUBJECT = 'a' * 40

  def setup
    @tmp = Dir.mktmpdir
    @saved = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = @tmp
    @site = FakeSite.new
    page(KEY)
  end

  def teardown
    ENV['XDG_STATE_HOME'] = @saved
    FileUtils.rm_rf(@tmp)
  end

  def page(key)
    data = { 'pr' => { 'number' => key.split('/').last.to_i, 'repo' => key.split('/').first(2).join('/') }, 'head' => { 'sha' => HEAD }, 'commits' => [{ 'sha' => HEAD }] }
    @site.put_page(key, { 'review-data.json' => JSON.generate(data) })
    @site.touch(key, 'review/meta', { 'pr' => { 'repo' => data['pr']['repo'] } })
    %w[f1 f2 f3].each { @site.touch(key, "findings/#{it}", { 'source' => 'claude', 'behavior_claim' => true, 'subject' => it, 'file' => 'a.rb', 'line' => 1 }) }
    FileUtils.mkdir_p(GenerateReviewArtifact::State.new(key).dir)
  end

  def reproduced(id)
    { 'finding' => id, 'verdict' => 'reproduced', 'qualifier' => 'introduced', 'level' => 'request', 'subject' => SUBJECT, 'pr_head' => HEAD,
      'spec_paths' => ['spec/a_spec.rb'], 'spec_text' => "it {}\n", 'expect' => { 'subject' => 'fail' }, 'display_command' => 'bin/rspec spec/a_spec.rb',
      'runs' => { 'subject' => { 'status' => 'failed', 'commit' => SUBJECT, 'failures' => [] } }, 'spec_digest' => 'x', 'at' => '2026-11-27T20:53:27Z' }
  end

  def skipped(id) = { 'finding' => id, 'verdict' => 'not_attempted', 'reason' => 'needs production data', 'at' => '2026-11-04T20:11:03Z' }

  def local_fix(key, id, checks)
    dir = File.join(GenerateReviewArtifact::State.new(key).dir, 'repro', id)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'fix.json'), JSON.generate('was' => { 'sha' => SUBJECT }, 'checks' => checks))
  end

  def seed
    @site.touch(KEY, 'repro/f1', reproduced('f1'))
    @site.touch(KEY, 'repro/f2', skipped('f2'))
    local_fix(KEY, 'f1', HEAD => { 'result' => 'fixed', 'examples' => [], 'at' => '2026-12-07T15:45:18Z' })
  end

  def migrate(*args)
    out = StringIO.new
    saved, $stdout = $stdout, out
    code = Migrate.run(args, site: @site)
    [code, out.string]
  ensure
    $stdout = saved
  end

  def docs(collection) = @site.docs(KEY, collection).to_h { [it['id'], it['data']] }

  def test_the_dry_run_names_what_it_would_write_and_writes_nothing
    seed
    code, out = migrate('--key', KEY)

    assert_equal 0, code
    assert_empty @site.writes
    refute @site.file(KEY, 'index.html')
    assert_includes out, "#{KEY}: 2 repro docs\n"
    assert_includes out, "  reproduction/f1-runner: reproduced, 1 fix result from this machine\n"
    assert_includes out, "  reproduction/f2-runner: not_attempted, no runner folder on this machine, so no fix results\n"
    assert_includes out, "  findings check and fix plan: the same before and after\n"
    assert_includes out, "  dry run: would re-render the page, write 2 reproduction docs and delete 2 repro docs\n"
    assert_includes out, "1 page to migrate, 0 refused, 2 records: 1 reproduced, 1 not_attempted; 1 with fix results\n"
  end

  def test_apply_re_renders_the_page_writes_the_runner_docs_and_deletes_the_repro_docs_in_one_write
    seed
    code, out = migrate('--key', KEY, '--apply')

    assert_equal 0, code
    assert_includes @site.file(KEY, 'index.html'), 'PR #7 Review'
    assert_equal 1, @site.writes.size
    assert_empty docs('repro')
    assert_equal %w[f1-runner f2-runner], docs('reproduction').keys.sort
    assert_equal 'fixed', Reproduction.fix_result([docs('reproduction')['f1-runner']], HEAD)
    assert_equal 'needs production data', Reproduction.runner_record(docs('reproduction')['f2-runner'])['reason']
    assert_includes out, "1 page migrated, 0 refused, 2 records: 1 reproduced, 1 not_attempted; 1 with fix results\n"
    assert_includes out, "  migrated: re-rendered the page, wrote 2 reproduction docs and deleted 2 repro docs\n"
  end

  def test_a_second_run_changes_nothing
    seed
    migrate('--key', KEY, '--apply')
    writes = @site.writes.size
    code, out = migrate('--key', KEY, '--apply')

    assert_equal 0, code
    assert_equal writes, @site.writes.size
    assert_includes out, "#{KEY}: nothing to migrate\n"
    assert_includes out, "0 pages migrated, 0 refused, 0 records; 0 with fix results\n"
  end

  def test_a_runner_doc_that_already_says_the_same_only_loses_its_old_repro_doc
    seed
    existing = Reproduction.runner_doc('f1', reproduced('f1'), repo: 'acme/shop', at: '2026-11-27T20:53:27Z')
    @site.touch(KEY, 'reproduction/f1-runner', existing)
    code, out = migrate('--key', KEY, '--apply')

    assert_equal 0, code
    assert_empty docs('repro')
    assert_includes out, "  reproduction/f1-runner: already there\n"
    assert_equal 'fixed', Reproduction.fix_result([docs('reproduction')['f1-runner']], HEAD)
  end

  def test_a_runner_doc_that_differs_refuses_the_page_and_nothing_is_written
    seed
    @site.touch(KEY, 'reproduction/f1-runner', Reproduction.runner_doc('f1', reproduced('f1').merge('verdict' => 'not_reproduced'), repo: 'acme/shop'))
    code, out = migrate('--key', KEY, '--apply')

    assert_equal 1, code
    assert_empty @site.writes
    refute @site.file(KEY, 'index.html')
    assert_includes out, "#{KEY}: refused: reproduction/f1-runner already exists and differs from repro/f1; compare them and delete the one that is wrong\n"
  end

  def test_a_page_whose_findings_check_would_change_is_refused
    @site.touch(KEY, 'repro/f1', reproduced('f2'))
    code, out = migrate('--key', KEY, '--apply')

    assert_equal 1, code
    assert_empty @site.writes
    assert_match(/#{KEY}: refused: findings check would change/, out)
  end

  def test_all_walks_every_local_review_with_a_page
    seed
    page('acme/shop/8')
    @site.touch('acme/shop/8', 'repro/f3', skipped('f3'))
    FileUtils.mkdir_p(GenerateReviewArtifact::State.new('acme/shop/9').dir)
    code, out = migrate('--all')

    assert_equal 0, code
    assert_includes out, "acme/shop/8: 1 repro doc\n"
    assert_includes out, "acme/shop/9: no page\n"
    assert_includes out, "2 pages to migrate, 0 refused, 3 records: 1 reproduced, 2 not_attempted; 1 with fix results\n"
  end

  def test_it_takes_one_of_key_or_all
    assert_raises(GenerateReviewArtifact::ReproUsage) { migrate }
    assert_raises(GenerateReviewArtifact::ReproUsage) { migrate('--all', '--key', KEY) }
  end

  def test_repro_migrate_is_a_repro_verb
    seed
    out = StringIO.new
    saved, $stdout = $stdout, out
    GenerateReviewArtifact::ReproCommand.run(['migrate', '--key', KEY], site: @site)
    assert_includes out.string, "#{KEY}: 2 repro docs\n"
  ensure
    $stdout = saved
  end
end
