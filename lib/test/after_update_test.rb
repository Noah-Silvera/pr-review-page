require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'fileutils'
require 'stringio'
require_relative '../after_update'

class AfterUpdateTest < Minitest::Test
  After = GenerateReviewArtifact::AfterUpdate

  def setup
    @dir = Dir.mktmpdir
    @calls = Hash.new(0)
    @results = Hash.new(0)
  end

  def teardown = FileUtils.rm_rf(@dir)

  def step(id, once: false) = { id:, once:, call: -> { @calls[id] += 1; @results[id] } }

  def steps = [step('every'), step('once', once: true)]

  def run_for(version, list = steps)
    out = StringIO.new
    [After.run(version:, steps: list, state_dir: @dir, out:), out.string]
  end

  def test_a_new_version_is_due_and_running_it_once_clears_that
    assert After.due?(version: '2.1.0', state_dir: @dir)
    code, = run_for('2.1.0')

    assert_equal 0, code
    refute After.due?(version: '2.1.0', state_dir: @dir)
    assert_equal({ 'every' => 1, 'once' => 1 }, @calls)
  end

  def test_the_next_version_runs_every_update_steps_again_and_once_steps_never
    run_for('2.1.0')
    assert After.due?(version: '2.2.0', state_dir: @dir)
    run_for('2.2.0')

    assert_equal({ 'every' => 2, 'once' => 1 }, @calls)
  end

  def test_a_failed_step_stays_due_is_retried_and_the_others_are_not_rerun
    @results['once'] = 1
    code, out = run_for('2.1.0')

    assert_equal 1, code
    assert_includes out, 'once: failed (exit 1)'
    assert After.due?(version: '2.1.0', state_dir: @dir)
    @results['once'] = 0
    run_for('2.1.0')

    assert_equal({ 'every' => 1, 'once' => 2 }, @calls)
    refute After.due?(version: '2.1.0', state_dir: @dir)
  end

  def test_a_step_that_raises_is_a_failure_with_its_message
    boom = { id: 'boom', once: false, call: -> { raise IOError, 'site unreachable' } }
    code, out = run_for('2.1.0', [boom])

    assert_equal 1, code
    assert_includes out, 'boom: failed (IOError: site unreachable)'
  end

  def test_each_failure_is_announced_once
    @results['once'] = 1
    run_for('2.1.0')

    assert_match(/once: failed \(exit 1\)/, After.announcement(version: '2.1.0', state_dir: @dir))
    assert_nil After.announcement(version: '2.1.0', state_dir: @dir)
  end

  def test_a_second_runner_while_one_holds_the_lock_does_nothing
    File.open(File.join(@dir, 'after-update.lock'), File::RDWR | File::CREAT) do |lock|
      lock.flock(File::LOCK_EX)
      code, out = run_for('2.1.0')

      assert_equal 0, code
      assert_includes out, 'already running'
    end
    assert_empty @calls
  end

  def test_start_spawns_only_when_due
    spawned = []
    After.start(version: '2.1.0', state_dir: @dir, installed: true, spawn: -> { spawned << it })
    run_for('2.1.0')
    After.start(version: '2.1.0', state_dir: @dir, installed: true, spawn: -> { spawned << it })

    assert_equal 1, spawned.size
    assert_equal File.join(@dir, 'after-update.log'), spawned.first
  end

  def test_start_spawns_nothing_when_run_from_a_checkout_rather_than_an_installed_plugin
    spawned = []
    After.start(version: '2.1.0', state_dir: @dir, installed: nil, spawn: -> { spawned << it })

    assert_empty spawned
  end
end
