require 'minitest/autorun'
require 'open3'
require 'json'

class PageOutcomeTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  T1 = '2026-11-21T10:00:00Z'.freeze

  def extract
    functions = %w[ghState status ruledOut ownOutcomes outcomeBucket].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[theirs].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    ["const S = { gh: {}, snapshot: { viewer: 'noah' } };", *consts, *functions].join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def candidate(extra = {})
    { 'id' => 'dropped-1', 'source' => 'claude', 'decision' => 'dropped', 'reason' => 'The guard already covers it', 'commit' => nil }.merge(extra)
  end

  def findings
    [
      candidate,
      { 'id' => 'f-dismissed', 'source' => 'claude', 'decision' => 'dropped', 'commit' => 'abc' },
      { 'id' => 'f-approved', 'source' => 'claude', 'decision' => 'approved', 'commit' => 'abc' },
      { 'id' => 'f-open', 'source' => 'claude', 'decision' => 'open', 'commit' => 'abc' },
      { 'id' => 'g-theirs', 'source' => 'github', 'author' => 'davide', 'decision' => 'open' }
    ]
  end

  def test_only_claudes_untouched_candidates_are_ruled_out
    cases = [candidate, candidate('commit' => 'abc'), candidate('decision' => 'open'), candidate('dropped_at' => T1),
             candidate('source' => 'github', 'author' => 'davide')]
    assert_equal [true, false, false, false, false], node("#{JSON.generate(cases)}.map(ruledOut)")
  end

  def test_the_outcome_counts_leave_ruled_out_candidates_and_others_comments_out
    got = node("(() => { const own = ownOutcomes(#{JSON.generate(findings)});" \
               "return { ids: own.map((f) => f.id), buckets: own.map(outcomeBucket), done: own.filter((f) => outcomeBucket(f) !== 'open').length, of: own.length }; })()")
    assert_equal %w[f-dismissed f-approved f-open], got['ids']
    assert_equal %w[dropped review open], got['buckets']
    assert_equal [2, 3], [got['done'], got['of']]
  end

  def test_the_review_page_folds_ruled_out_candidates
    assert_includes PAGE, 'Ruled out by Claude · '
    assert_includes PAGE, 'S.ruledOpen = e.target.open'
  end
end
