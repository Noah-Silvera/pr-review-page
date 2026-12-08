require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'fileutils'
require 'stringio'
require 'digest'
require_relative '../after_update'
require_relative 'fake_site'

class AfterUpdateStepsTest < Minitest::Test
  Commands = GenerateReviewArtifact::Commands
  OLD = 'acme/shop/7'.freeze
  CURRENT = 'acme/shop/8'.freeze
  NONE = 'acme/shop/9'.freeze
  HEAD = 'c' * 40

  def setup
    @tmp = Dir.mktmpdir
    @saved = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = @tmp
    @site = FakeSite.new
    [OLD, CURRENT].each { page(it) }
    FileUtils.mkdir_p(GenerateReviewArtifact::State.new(NONE).dir)
    @site.touch(OLD, 'repro/f1', { 'finding' => 'f1', 'verdict' => 'not_attempted', 'reason' => 'needs production data', 'at' => '2026-11-04T20:11:03Z' })
    quietly { Commands.publish_page(@site, CURRENT) }
  end

  def teardown
    ENV['XDG_STATE_HOME'] = @saved
    FileUtils.rm_rf(@tmp)
  end

  def page(key)
    data = { 'pr' => { 'number' => key.split('/').last.to_i, 'repo' => 'acme/shop' }, 'head' => { 'sha' => HEAD }, 'commits' => [{ 'sha' => HEAD }] }
    @site.put_page(key, { 'index.html' => '<html>old</html>', 'review-data.json' => JSON.generate(data) })
    @site.touch(key, 'review/meta', { 'pr' => { 'repo' => 'acme/shop' } })
    @site.touch(key, 'findings/f1', { 'source' => 'claude', 'behavior_claim' => true, 'subject' => 'f1', 'file' => 'a.rb', 'line' => 1 })
    FileUtils.mkdir_p(GenerateReviewArtifact::State.new(key).dir)
  end

  def quietly
    saved, $stdout = $stdout, StringIO.new
    yield
  ensure
    $stdout = saved
  end

  def snapshot = [OLD, CURRENT, NONE].to_h { [it, [@site.file(it, 'index.html')&.then { Digest::SHA256.hexdigest(it) }, @site.page?(it) ? @site.docs(it) : nil]] }

  def steps = GenerateReviewArtifact::AfterUpdate.steps(@site)

  def test_every_step_succeeds_twice_and_the_second_run_writes_nothing
    steps.each do |step|
      first = quietly { step[:call].call }
      after_first = snapshot
      second = quietly { step[:call].call }

      assert_equal [0, 0], [first, second], step[:id]
      assert_equal after_first, snapshot, "#{step[:id]} wrote again on its second run"
    end
  end

  def test_step_ids_are_unique
    ids = steps.map { it[:id] }

    assert_equal ids.uniq, ids
  end
end
