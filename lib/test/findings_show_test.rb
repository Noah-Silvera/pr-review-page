require 'minitest/autorun'
require 'json'
require_relative 'fake_site'
require_relative '../findings_show'

class FindingsShowTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Show = GenerateReviewArtifact::FindingsShow
  KEY = 'acme/shop/7'.freeze
  F1 = { 'source' => 'claude', 'label' => 'issue', 'tag' => 'blocking', 'decision' => 'open', 'file' => 'a.rb', 'line' => 3, 'commit' => '1' * 40,
         'subject' => 'Total counts twice', 'explanation' => 'It adds twice.', 'impact' => 'Carts are charged twice.',
         'reproduction_steps' => "1. Add two items\n2. Open the cart", 'body' => 'a draft comment' }.freeze

  def setup
    @site = FakeSite.new
    @site.touch(KEY, 'findings/f1', F1)
  end

  def seed_list
    @site.touch(KEY, 'findings/f2', F1.merge('tag' => 'non-blocking', 'decision' => 'dropped', 'subject' => 'Name the step', 'line' => 1))
    @site.touch(KEY, 'check/f1', { 'finding' => 'f1', 'head' => '2' * 40, 'at' => '2026-12-08T10:00:00Z', 'verdict' => 'fixed', 'decided_by' => ['spec'] })
  end

  def list(*args) = capture_io { Show.list([KEY, *args], site: @site) }.first

  def show(*args) = capture_io { Show.show([KEY, *args], site: @site) }.first

  def test_show_prints_the_finding_fields_a_reply_needs
    assert_equal <<~TEXT, show('f1')
      f1  a.rb:3  issue, blocking, open
      Total counts twice

      Explanation:
      It adds twice.

      Impact:
      Carts are charged twice.

      Reproduction steps:
      1. Add two items
      2. Open the cart
    TEXT
  end

  def test_show_json_gives_the_same_fields
    expected = { 'id' => 'f1' }.merge(F1.slice('subject', 'label', 'tag', 'decision', 'file', 'line', 'commit', 'explanation', 'impact', 'reproduction_steps'))

    assert_equal expected, JSON.parse(show('f1', '--json'))
  end

  def test_show_refuses_an_unknown_finding_and_a_missing_id
    error = assert_raises(Refused) { show('f9') }
    assert_equal 'no such finding f9 on acme/shop/7', error.message

    error = assert_raises(Refused) { capture_io { Show.show([KEY], site: @site) } }
    assert_equal Show::SHOW_USAGE, error.message
  end

  def test_list_prints_one_row_per_finding_with_its_tag_decision_and_latest_fix_check
    seed_list

    assert_equal <<~TEXT, list
      f1  blocking  open  fixed at 2222222222  a.rb:3  Total counts twice
      f2  non-blocking  dropped  not checked  a.rb:1  Name the step
    TEXT
  end

  def test_list_json_gives_each_finding_with_its_check
    seed_list

    rows = JSON.parse(list('--json'))

    assert_equal [{ 'id' => 'f1', 'tag' => 'blocking', 'decision' => 'open', 'file' => 'a.rb', 'line' => 3, 'subject' => 'Total counts twice',
                    'check' => { 'verdict' => 'fixed', 'head' => '2' * 40, 'at' => '2026-12-08T10:00:00Z' } },
                  { 'id' => 'f2', 'tag' => 'non-blocking', 'decision' => 'dropped', 'file' => 'a.rb', 'line' => 1, 'subject' => 'Name the step', 'check' => nil }], rows
  end

  def test_list_needs_exactly_the_key
    error = assert_raises(Refused) { capture_io { Show.list([], site: @site) } }

    assert_equal Show::LIST_USAGE, error.message
  end
end
