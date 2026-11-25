require 'minitest/autorun'
require 'open3'
require 'json'

class PageTextAtTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    lines = [PAGE[/^const allCommits = .*$/], *%w[commitOf commitIndex headText baseText].map { PAGE[/^function #{it}\(.*$/] }]
    text_at = PAGE[/^function textAt\(.*?^}$/m]
    flunk 'a page function was not found at the start of a line' if [*lines, text_at].any?(&:nil?)
    [*lines, text_at, 'const S = {};'].join("\n")
  end

  def run_node(body)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('timeout', '10', 'node', '-e', "#{extract}\nconsole.log(JSON.stringify((() => { #{body} })()));")
    assert status.success?, "node failed or ran past 10s: #{err}"
    JSON.parse(out)
  end

  def test_a_rewritten_commit_that_did_not_change_the_file_shows_its_pinned_text
    got = run_node(<<~JS)
      S.data = { commits: [{ sha: 'c1', files: [] }], head: { sha: 'c1', files: [] },
                 rewritten_commits: [{ sha: 'old', files: [{ path: 'db/sample.sql', blob: null }] }],
                 blobs: { 'old:app.rb': 'x\\ny\\n' } };
      return [textAt('old', 'app.rb'), textAt('old', 'lib/other.rb')];
    JS
    assert_equal ["x\ny\n", nil], got
  end
end
