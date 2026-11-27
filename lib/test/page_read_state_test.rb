require 'minitest/autorun'
require 'open3'
require 'json'

class PageReadStateTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    functions = %w[hash53 viewedId generated readOf unreadCommits earlierShas changedSinceViewed].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    lines = %w[const\ viewedIds const\ isViewed const\ countedFiles const\ GENERATED const\ pushList let\ earlierFor let\ viewedFor].map do |start|
      PAGE[/^#{start} = .*$/] or flunk "#{start} not found at the start of a line"
    end
    [*lines, *functions, 'const S = {};'].join("\n")
  end

  def run_node(body)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('timeout', '10', 'node', '-e', "#{extract}\nconsole.log(JSON.stringify((() => { #{body} })()));")
    assert status.success?, "node failed or ran past 10s: #{err}"
    JSON.parse(out)
  end

  def file(path, patch = "@@ -1 +1 @@\n+#{path}") = { 'path' => path, 'patch' => patch }

  def test_read_of_a_commit_without_files_counts_nothing
    got = run_node(<<~JS)
      S.viewed = {};
      return readOf({ sha: 'c' });
    JS
    assert_equal({ 'seen' => 0, 'total' => 0 }, got)
  end

  def test_earlier_shas_walks_back_through_every_push
    got = run_node(<<~JS)
      S.pushes = { log: { pushes: [{ changes: [{ sha: 'b', from: 'a' }] }, { changes: [{ sha: 'c', from: 'b' }, { sha: 'x', from: 'x' }, { sha: 'n' }] }] } };
      return ['c', 'b', 'a', 'x', 'n'].map((sha) => [...earlierShas(sha)]);
    JS
    assert_equal [%w[b a], %w[a], [], [], []], got
  end

  def test_earlier_shas_stops_on_a_loop
    got = run_node(<<~JS)
      S.pushes = { log: { pushes: [{ changes: [{ sha: 'p', from: 'q' }] }, { changes: [{ sha: 'q', from: 'p' }] }] } };
      return [...earlierShas('p')];
    JS
    assert_equal %w[q p], got
  end

  def test_changed_since_viewed_lists_files_viewed_only_in_an_earlier_version
    files = [file('app.rb'), file('lib/now.rb'), file('Gemfile.lock'), file('lib/new.rb')]
    got = run_node(<<~JS)
      const c = { sha: 'c', files: #{JSON.generate(files)} };
      S.pushes = { log: { pushes: [{ changes: [{ sha: 'c', from: 'b' }] }] } };
      S.viewed = { old1: { path: 'app.rb', commit: 'b' }, old2: { path: 'lib/now.rb', commit: 'b' }, old3: { path: 'Gemfile.lock', commit: 'b' }, other: { path: 'lib/new.rb', commit: 'z' } };
      S.viewed[viewedId(c.files[1])] = { path: 'lib/now.rb', commit: 'c' };
      return changedSinceViewed(c).map((f) => f.path);
    JS
    assert_equal ['app.rb'], got
  end

  def test_changed_since_viewed_is_empty_without_an_earlier_version_and_null_before_the_docs
    got = run_node(<<~JS)
      const c = { sha: 'c', files: #{JSON.generate([file('app.rb')])} };
      const before = changedSinceViewed(c);
      S.pushes = { log: { pushes: [] } };
      S.viewed = { old1: { path: 'app.rb', commit: 'b' } };
      return [before, changedSinceViewed(c)];
    JS
    assert_equal [nil, []], got
  end

  def test_unread_commits_skips_read_and_all_generated_commits
    got = run_node(<<~JS)
      const read = #{JSON.generate(file('lib/read.rb'))};
      S.data = { commits: [{ sha: 'c1', files: [#{JSON.generate(file('Gemfile.lock'))}] }, { sha: 'c2', files: [#{JSON.generate(file('app.rb'))}, read] }, { sha: 'c3', files: [read] }] };
      const before = unreadCommits();
      S.viewed = { [viewedId(read)]: { path: 'lib/read.rb', commit: 'c3' } };
      return [before, unreadCommits().map(({ i, read }) => [i, read])];
    JS
    assert_equal [nil, [[2, { 'seen' => 1, 'total' => 2 }]]], got
  end
end
