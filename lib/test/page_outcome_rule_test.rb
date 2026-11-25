require 'minitest/autorun'
require 'open3'
require 'json'

class PageOutcomeRuleTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/outcome.json', __dir__)))

  def extract
    functions = %w[ghState status ruledOut ownOutcomes outcomeBucket].map do |name|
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
end
