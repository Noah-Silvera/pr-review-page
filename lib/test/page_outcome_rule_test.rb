require 'minitest/autorun'
require 'open3'
require 'json'

class PageOutcomeRuleTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/outcome.json', __dir__)))

  def extract
    functions = %w[ghState status ruledOut ownOutcomes outcomeBucket outcomeSummary].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    theirs = PAGE[/^const theirs = .*$/] or flunk 'const theirs not found'
    ['const S = { gh: {}, snapshot: {} };', 'const fmtTime = (t) => t;', theirs, *functions].join("\n")
  end

  def run_cases
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = "#{extract}\nconst d = #{JSON.generate(FIXTURE)};\n" \
             'console.log(JSON.stringify(d.cases.map((c) => { S.gh = c.gh ? { [c.finding.id]: c.gh } : {}; ' \
             'S.snapshot = c.no_viewer ? {} : { viewer: d.viewer }; ' \
             'return ownOutcomes([c.finding]).length ? outcomeBucket(c.finding) : null; })));'
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def test_every_fixture_case_lands_in_its_expected_bucket
    names = FIXTURE['cases'].map { it['name'] }
    assert_equal names.zip(FIXTURE['cases'].map { it['expect'] }), names.zip(run_cases)
  end

  def test_the_outcome_bar_counts_one_pull_request_of_every_fixture_case
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    cases = FIXTURE['cases'].reject { it['no_viewer'] }.each_with_index.map { |c, i| c.merge('finding' => c['finding'].merge('id' => "f#{i}")) }
    script = "#{extract}\nconst cases = #{JSON.generate(cases)};\n" \
             "S.snapshot = { viewer: #{JSON.generate(FIXTURE['viewer'])} };\n" \
             'cases.forEach((c) => { if (c.gh) S.gh[c.finding.id] = c.gh; });' \
             'const o = outcomeSummary(cases.map((c) => c.finding));' \
             'console.log(JSON.stringify({ buckets: Object.fromEntries(Object.entries(o.buckets).map(([k, v]) => [k, v.length])), own: o.own.length, decided: o.decided }));'
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    expected = cases.map { it['expect'] }.compact
    buckets = %w[review posted parked dropped open].to_h { |k| [k, expected.count(k)] }
    assert_equal({ 'buckets' => buckets, 'own' => expected.size, 'decided' => expected.size - buckets['open'] }, JSON.parse(out))
  end

  def test_the_pr_page_bar_and_the_top_bar_count_through_one_summary
    assert_includes PAGE[/^function reviewView\(.*?^}$/m], 'outcomeSummary(all)'
    assert_includes PAGE[/^function reviewView\(.*?^}$/m], 'const toDecide = buckets.open.length;'
    assert_includes PAGE[/^function topBar\(.*?^}$/m], 'outcomeSummary(list())'
  end
end
