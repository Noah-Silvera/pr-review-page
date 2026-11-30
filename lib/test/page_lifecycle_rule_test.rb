require 'minitest/autorun'
require 'open3'
require 'json'

class PageLifecycleRuleTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/lifecycle.json', __dir__)))

  def extract
    functions = %w[doneMoment reopenMoment needsCall lifecycle].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[EPOCH later latest myLatest].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def run_cases
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    script = "#{extract}\nconst d = #{JSON.generate(FIXTURE)};\n" \
             "console.log(JSON.stringify(d.cases.map((c) => lifecycle(c.finding, c.gh, c.check, d.viewer, c.my_replies || []))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def test_every_fixture_case_gets_its_expected_state
    got = run_cases
    FIXTURE['cases'].each_with_index do |c, i|
      assert_equal c['expect'], got[i], c['name']
    end
  end

  def test_the_page_files_the_sidebar_by_state_not_by_handled
    refute_includes PAGE, 'Back to handled'
    assert_includes PAGE, "x.state === 'done'"
  end
end
