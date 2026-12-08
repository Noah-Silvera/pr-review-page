require 'tmpdir'
require_relative 'placement_fixture'
require_relative 'fake_site'
require_relative '../commands'

class ThreadsPlacementTest < Minitest::Test
  include PlacementFixture
  Commands = GenerateReviewArtifact::Commands
  KEY = 'acme/shop/7'.freeze

  def setup
    @site = FakeSite.new
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) })
    @dir = Dir.mktmpdir
    @saved_state_home = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = @dir
  end

  def teardown
    @saved_state_home ? ENV['XDG_STATE_HOME'] = @saved_state_home : ENV.delete('XDG_STATE_HOME')
    FileUtils.remove_entry(@dir)
  end

  def put(doc) = @site.touch(KEY, "threads/#{doc['id']}", doc['data'])

  def listed = JSON.parse(capture_io { Commands.threads(@site, KEY) }.first).to_h { [it['id'], it] }

  def answer(id) = capture_io { Commands.answer(@site, KEY, id, 'It holds.') }

  def test_threads_marks_a_thread_on_a_rewritten_commit_as_moved_with_its_placed_commit_and_line
    put(thread('q1', status: 'sent'))
    put(thread('q2', status: 'sent', commit: C1))

    rows = listed

    assert_equal({ 'from' => OLD, 'commit' => C1, 'line' => 2, 'outdated' => false }, rows['q1']['moved'])
    refute rows['q2'].key?('moved')
  end

  def test_threads_says_when_a_moved_thread_has_no_current_line
    put(thread('q1', status: 'sent', start: 1))

    assert_equal({ 'from' => OLD, 'commit' => C1, 'line' => nil, 'outdated' => true }, listed['q1']['moved'])
  end

  def test_answer_on_a_moved_thread_warns_where_to_read_and_still_answers
    put(thread('q1', status: 'sent'))

    out, err = answer('q1')

    assert_equal "answered q1\n", out
    assert_equal "warning: thread q1 is on #{OLD[0, 10]}, which the PR no longer has; its line is now #{C1[0, 10]} a.rb:2, so read the code there\n", err
    assert_equal 'answered', @site.doc(KEY, 'threads', 'q1')['data']['status']
  end

  def test_answer_on_a_moved_thread_with_no_current_line_says_so
    put(thread('q1', status: 'sent', start: 1))

    _out, err = answer('q1')

    assert_equal "warning: thread q1 is on #{OLD[0, 10]}, which the PR no longer has, and no current commit holds its line; say so in the answer\n", err
  end

  def test_answer_on_a_current_commit_warns_nothing
    put(thread('q1', status: 'sent', commit: C1))

    assert_equal ["answered q1\n", ''], answer('q1')
  end
end
