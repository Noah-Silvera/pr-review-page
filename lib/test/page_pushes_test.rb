require 'minitest/autorun'
require 'open3'
require 'json'

class PagePushesTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/pushes_changes.json', __dir__)))
  FUNCTIONS = %w[changedLines overlap closestSha pairs pushChange pushSize pushCompare changes interdiff pushIndex stackRows parseRange changeLabel messageChanged pushCommit filesDiffering newLineCount sideChips].freeze
  ONE = "@@ -0,0 +1,2 @@\n+one\n+two".freeze
  TWO = "@@ -1,2 +1,3 @@\n+one\n+three\n-two".freeze

  def extract
    functions = FUNCTIONS.map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }
    consts = %w[PAIR_OVERLAP rangeRows].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def node(setup, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = "#{extract}\n#{setup}\nconsole.log(JSON.stringify(#{expression}));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def commit(sha, title, patch = ONE, path = 'a.rb') = { 'sha' => sha, 'title' => title, 'files' => [{ 'path' => path, 'patch' => patch }] }

  def test_every_fixture_case_gets_its_expected_changes
    got = node("const d = #{JSON.generate(FIXTURE)};", 'd.cases.map((c) => changes(c.before, c.after))')
    FIXTURE['cases'].each_with_index { |c, i| assert_equal c['expect'], got[i], c['name'] }
  end

  def test_changed_lines_are_the_plus_and_minus_rows_with_their_path
    got = node("const commit = #{JSON.generate(commit('a', 'T', TWO))};", '[...changedLines(commit)]')
    assert_equal ["a.rb\t+one", "a.rb\t+three", "a.rb\t-two"], got
  end

  def test_pairs_matches_the_ruby_rule_for_a_unique_title_and_for_overlap
    setup = "const old = #{JSON.generate([commit('o1', 'Same'), commit('o2', 'Retitled', "@@ -0,0 +1,4 @@\n+a\n+b\n+c\n+d")])};" \
            "const now = #{JSON.generate([commit('n1', 'Same'), commit('n2', 'Other', "@@ -0,0 +1,4 @@\n+a\n+b\n+c\n+e")])};"
    assert_equal [%w[o1 n1], %w[o2 n2]], node(setup, '[...pairs(old, now)]')
  end

  def test_interdiff_shows_only_rows_one_side_has_and_counts_the_files_the_push_left_alone
    old = { 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }, { 'path' => 'b.rb', 'patch' => "@@ -0,0 +1 @@\n+x" }] }
    new = { 'files' => [{ 'path' => 'a.rb', 'patch' => TWO }, { 'path' => 'b.rb', 'patch' => "@@ -0,0 +1 @@\n+x" }, { 'path' => 'c.rb', 'patch' => "@@ -0,0 +1 @@\n+new" }] }
    got = node("const old = #{JSON.generate(old)}, now = #{JSON.generate(new)};", 'interdiff(old, now)')
    assert_equal({ 'files' => [{ 'path' => 'a.rb', 'rows' => [{ 'type' => '-', 'text' => '+two' }, { 'type' => '+', 'text' => '+three' }, { 'type' => '+', 'text' => '-two' }] },
                               { 'path' => 'c.rb', 'rows' => [{ 'type' => '+', 'text' => '+new' }] }],
                   'unchanged' => ['b.rb'] }, got)
  end

  def test_interdiff_of_a_pure_rebase_has_no_files
    same = { 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }] }
    got = node("const one = #{JSON.generate(same)};", 'interdiff(one, one)')
    assert_equal({ 'files' => [], 'unchanged' => ['a.rb'] }, got)
  end

  def range_setup
    heads = %w[aaaaaaaaaa11 bbbbbbbbbb22 cccccccccc33]
    pushes = [
      { 'n' => 1, 'head' => heads[0], 'commits' => [{ 'sha' => 'k1', 'title' => 'Keep' }, { 'sha' => 'm1', 'title' => 'Amend' }, { 'sha' => 'd1', 'title' => 'Drop' }] },
      { 'n' => 2, 'head' => heads[1], 'commits' => [{ 'sha' => 'k1', 'title' => 'Keep' }, { 'sha' => 'm2', 'title' => 'Amend' }, { 'sha' => 'd1', 'title' => 'Drop' }] },
      { 'n' => 3, 'head' => heads[2], 'commits' => [{ 'sha' => 'k1', 'title' => 'Keep' }, { 'sha' => 'm3', 'title' => 'Amend' }, { 'sha' => 'r3', 'title' => 'Fresh' }] }
    ]
    files = {
      'k1' => commit('k1', 'Keep', ONE, 'k.rb')['files'], 'm1' => commit('m1', 'Amend')['files'], 'm2' => commit('m2', 'Amend', TWO)['files'],
      'm3' => commit('m3', 'Amend', TWO)['files'], 'd1' => commit('d1', 'Drop', "@@ -0,0 +1,2 @@\n+q\n+w", 'd.rb')['files'],
      'r3' => commit('r3', 'Fresh', "@@ -0,0 +1,2 @@\n+x\n+y", 'r.rb')['files']
    }
    "const pushes = #{JSON.generate(pushes)}; const FILES = #{JSON.generate(files)}; const commitFiles = (sha) => FILES[sha] || null; const commitMessage = (c) => c.message ?? null;"
  end

  def test_range_rows_compose_the_first_and_last_push_and_drop_unchanged
    got = node(range_setup, "rangeRows(pushes, 'aaaaaaaaaa', 'cccccccccc33')").map { |r| r.values_at('sha', 'kind', 'from', 'plus', 'minus') }
    assert_equal [['m3', 'rewritten', 'm1', 2, 1], ['r3', 'new', nil, 2, 0], ['d1', 'dropped', nil, nil, nil]], got
  end

  def test_range_rows_of_one_push_and_of_a_reversed_range
    one = node(range_setup, "rangeRows(pushes, 'aaaaaaaaaa', 'bbbbbbbbbb')").map { |r| r.values_at('sha', 'kind') }
    assert_equal [%w[m2 rewritten]], one
    assert_equal one, node(range_setup, "rangeRows(pushes, 'bbbbbbbbbb', 'aaaaaaaaaa')").map { |r| r.values_at('sha', 'kind') }
  end

  def test_range_between_a_push_and_itself_or_an_unknown_head_is_empty
    assert_equal [], node(range_setup, "rangeRows(pushes, 'aaaaaaaaaa', 'aaaaaaaaaa')")
    assert_equal [], node(range_setup, "rangeRows(pushes, 'aaaaaaaaaa', 'ffffffffff')")
  end

  def test_a_push_is_found_by_a_prefix_of_at_least_ten_characters
    got = node(range_setup, "[pushIndex(pushes, 'bbbbbbbbbb'), pushIndex(pushes, 'bbbbbbbbbb22'), pushIndex(pushes, 'bbbbbbbbb'), pushIndex(pushes, 'dddddddddd')]")
    assert_equal [1, 1, -1, -1], got
  end

  def test_the_range_in_a_hash_is_two_hex_tokens
    got = node('', "[parseRange('aaaaaaaaaa..bbbbbbbbbb'), parseRange('aaaaaaaaa..bbbbbbbbbb'), parseRange('nonsense'), parseRange(undefined)]")
    assert_equal [{ 'from' => 'aaaaaaaaaa', 'to' => 'bbbbbbbbbb' }, nil, nil, nil], got
  end

  def test_chip_labels
    rows = [{ 'kind' => 'rewritten', 'plus' => 4, 'minus' => 9 }, { 'kind' => 'rewritten', 'plus' => nil, 'minus' => nil }, { 'kind' => 'rebased' }, { 'kind' => 'new' }, { 'kind' => 'dropped' }, { 'kind' => 'unchanged' }]
    assert_equal ['rewritten · +4 −9', 'rewritten', 'rebased, same diff', 'new', 'dropped', 'unchanged'], node("const rows = #{JSON.generate(rows)};", 'rows.map(changeLabel)')
  end

  def worded(sha, title, patch, text, path = 'a.rb') = commit(sha, title, patch, path).merge('message' => text)

  def side_texts(before, after, sha)
    setup = "const before = #{JSON.generate(before)}, after = #{JSON.generate(after)}; const commitMessage = (c) => c.message ?? null;" \
            "const row = changes(before, after).find((r) => r.sha === '#{sha}'); const now = after.find((c) => c.sha === '#{sha}');"
    node(setup, 'sideChips(row, now, before).map((c) => c.text)')
  end

  def test_a_commit_split_out_of_a_baseline_commit_gets_no_chip
    big = commit('o1', 'Big', "@@ -0,0 +1,4 @@\n+one\n+two\n+three\n+four")
    part = commit('n1', 'Part', "@@ -0,0 +1 @@\n+one")
    assert_equal [], side_texts([big], [part], 'n1')
  end

  def test_a_commit_with_lines_the_baseline_lacks_says_how_many_are_new
    big = commit('o1', 'Big', "@@ -0,0 +1,2 @@\n+one\n+two")
    assert_equal ['1 new line'], side_texts([big], [commit('n1', 'Other', "@@ -0,0 +1,2 @@\n+one\n+x")], 'n1')
    assert_equal ['2 new lines'], side_texts([big], [commit('n1', 'Other', "@@ -0,0 +1,3 @@\n+one\n+x\n+y")], 'n1')
  end

  def test_the_baseline_union_spans_every_baseline_commit
    one = commit('o1', 'One', "@@ -0,0 +1,4 @@\n+one\n+p\n+q\n+r")
    two = commit('o2', 'Two', "@@ -0,0 +1,4 @@\n+two\n+s\n+t\n+u")
    assert_equal [], side_texts([one, two], [commit('n1', 'Both', "@@ -0,0 +1,2 @@\n+one\n+two")], 'n1')
  end

  def test_a_new_commit_gets_no_chip_when_its_files_or_a_baseline_commits_files_are_missing
    one = commit('o1', 'One', "@@ -0,0 +1 @@\n+one")
    assert_equal [], side_texts([one], [{ 'sha' => 'n1', 'title' => 'Other', 'files' => nil }], 'n1')
    assert_equal [], side_texts([{ 'sha' => 'o1', 'title' => 'One', 'files' => nil }, one.merge('sha' => 'o2', 'title' => 'Two')], [commit('n1', 'Other', "@@ -0,0 +1 @@\n+x")], 'n1')
  end

  def test_a_reordered_commit_and_an_unchanged_commit_get_no_chip
    a = commit('a1', 'First', ONE, 'a.rb')
    b = commit('b1', 'Second', ONE, 'b.rb')
    after = [commit('b2', 'Second', ONE, 'b.rb'), commit('a2', 'First', ONE, 'a.rb')]
    assert_equal [], side_texts([a, b], after, 'b2')
    assert_equal [], side_texts([a, b], [a, b], 'a1')
  end

  def test_a_paired_commit_counts_the_files_whose_changed_lines_differ
    before = [{ 'sha' => 'o1', 'title' => 'Add', 'files' => [{ 'path' => 'a.rb', 'patch' => ONE }, { 'path' => 'b.rb', 'patch' => ONE }, { 'path' => 'c.rb', 'patch' => ONE }] }]
    after = [{ 'sha' => 'n1', 'title' => 'Add', 'files' => [{ 'path' => 'a.rb', 'patch' => TWO }, { 'path' => 'b.rb', 'patch' => TWO }, { 'path' => 'c.rb', 'patch' => ONE }] }]
    assert_equal ['2 files changed · +4 −2'], side_texts(before, after, 'n1')
    assert_equal ['1 file changed · +2 −1'], side_texts([commit('o1', 'Add')], [commit('n1', 'Add', TWO)], 'n1')
  end

  def test_a_paired_commit_without_files_keeps_the_plain_changed_chip
    assert_equal ['changed'], side_texts([commit('o1', 'Add').merge('files' => nil)], [commit('n1', 'Add')], 'n1')
  end

  def test_a_message_that_differs_from_the_baseline_one_is_a_chip_of_its_own
    assert_equal ['message changed'], side_texts([worded('o1', 'Add', ONE, 'Add')], [worded('n1', 'Add', ONE, "Add\n\nwhy")], 'n1')
    assert_equal ['1 file changed · +2 −1', 'message changed'], side_texts([worded('o1', 'Add', ONE, 'Add')], [worded('n1', 'Add', TWO, "Add\n\nwhy")], 'n1')
    assert_equal [], side_texts([worded('o1', 'Add', ONE, 'Add')], [worded('n1', 'Add', ONE, "Add\n")], 'n1')
  end

  def test_a_message_unknown_on_either_side_gives_no_message_chip
    assert_equal [], side_texts([commit('o1', 'Add')], [worded('n1', 'Add', ONE, 'Add')], 'n1')
    assert_equal [], side_texts([worded('o1', 'Add', ONE, 'Add')], [commit('n1', 'Add')], 'n1')
  end

  def test_the_page_message_of_a_commit_comes_from_the_page_then_the_pcommit_then_the_log
    setup = "const S = { data: { commits: [{ sha: 'a', message: 'page' }], rewritten_commits: [] }, pcommit: { a: { message: 'pc' }, b: { message: 'pc-b' } } };" \
            "const allCommits = () => [...S.data.commits, ...S.data.rewritten_commits];" \
            "#{PAGE[/^function commitMessage\(.*?^}$/m]}"
    assert_equal ['page', 'pc-b', 'log', nil], node(setup, "[commitMessage({ sha: 'a', message: 'log' }), commitMessage({ sha: 'b', message: 'log' }), commitMessage({ sha: 'c', message: 'log' }), commitMessage({ sha: 'd' })]")
  end

  def test_the_page_routes_the_range_hashes_and_hides_pushes_without_a_log
    assert_includes PAGE, "hash.startsWith('changes-')"
    assert_includes PAGE, "db.collection('pushes')"
    assert_includes PAGE, "db.collection('pcommit')"
    assert_includes PAGE, 'pushes.length >= 2 ? linkRow(pushesHref('
  end
end
