require 'minitest/autorun'
require 'open3'
require 'json'

class PageProblemsTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  REASON = 'steps do not link the review app https://qa.example/'.freeze

  def groups(problems, known: %w[f2 f3 f5], skip: [])
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    fn = PAGE[/^function problemGroups\(.*?^}$/m] or flunk 'problemGroups( not found at the start of a line'
    expression = "problemGroups(#{problems.to_json}, (id) => #{known.to_json}.includes(id), (p) => #{skip.to_json}.includes(p))"
    out, err, status = Open3.capture3('node', '-e', "#{fn}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_the_same_reason_on_several_findings_is_one_group
    result = groups(["f2: #{REASON}", "f3: #{REASON}", "f5: no review app for the PR head"])
    assert_equal [{ 'reason' => REASON, 'ids' => %w[f2 f3] }, { 'reason' => 'no review app for the PR head', 'ids' => %w[f5] }], result['groups']
    assert_empty result['loose']
  end

  def test_a_problem_that_is_not_about_a_finding_stays_a_plain_banner
    result = groups(['pushes: rate limited', "f2: #{REASON}"])
    assert_equal ['pushes: rate limited'], result['loose']
    assert_equal [%w[f2]], result['groups'].map { it['ids'] }
  end

  def test_a_skipped_problem_is_dropped
    result = groups(["f2: #{REASON}", "f3: #{REASON}"], skip: ["f2: #{REASON}"])
    assert_equal [%w[f3]], result['groups'].map { it['ids'] }
  end

  def test_finding_problems_no_longer_stack_as_banners_on_every_page
    refute_match(/for \(const p of snap\?\.problems/, PAGE)
    assert_includes PAGE[/^function banners\(.*?^}$/m], 'problemSplit().loose'
  end

  def test_only_the_overview_shows_the_grouped_rows_and_a_finding_shows_its_own
    assert_equal 1, PAGE.scan('problemRow()').size
    assert_equal 2, PAGE.scan('findingProblemLine(id)').size
  end
end
