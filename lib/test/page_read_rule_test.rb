require 'minitest/autorun'
require 'open3'
require 'json'

class PageReadRuleTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))
  FIXTURE = JSON.parse(File.read(File.expand_path('fixtures/read.json', __dir__)))

  def extract
    functions = %w[hash53 viewedId generated generatedReason readOf].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[viewedIds isViewed countedFiles GENERATED].map do |name|
      PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found at the start of a line"
    end
    [*consts, *functions, 'const S = { viewed: null };'].join("\n")
  end

  def run_node(body)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconst d = #{JSON.generate(FIXTURE)};\nconsole.log(JSON.stringify(#{body}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_every_file_gets_its_expected_viewed_id
    ids = run_node('d.files.map(({ name, expect_id, ...file }) => viewedId(file))')
    assert_equal FIXTURE['files'].map { [it['name'], it['expect_id']] }, FIXTURE['files'].map { it['name'] }.zip(ids)
  end

  def test_every_path_is_generated_or_not_as_expected
    flags = run_node('d.generated.map((g) => generated(g.path))')
    assert_equal FIXTURE['generated'].map { [it['path'], it['expect']] }, FIXTURE['generated'].map { it['path'] }.zip(flags)
  end

  def test_every_generated_path_names_why_and_no_other_path_does
    reasons = FIXTURE['generated'].map { it['path'] }.zip(run_node('d.generated.map((g) => generatedReason(g.path))')).to_h
    assert_equal(FIXTURE['generated'].reject { it['expect'] }.map { it['path'] }, reasons.select { |_, r| r.nil? }.keys)
    assert_equal({ 'spec/fixtures/vcr_cassettes/a.yml' => 'VCR cassette', 'spec/vcr_x/y.yml' => 'VCR cassette', 'Gemfile.lock' => 'Lockfile',
                   'web/package-lock.json' => 'Lockfile', 'db/schema.rb' => 'Schema dump', 'db/structure.sql' => 'Schema dump', 'x.min.js' => 'Minified' },
                 reasons.slice('spec/fixtures/vcr_cassettes/a.yml', 'spec/vcr_x/y.yml', 'Gemfile.lock', 'web/package-lock.json', 'db/schema.rb', 'db/structure.sql', 'x.min.js'))
  end

  def test_every_pull_request_counts_its_commits_read_as_expected
    got = run_node(<<~JS)
      d.prs.map((p) => {
        S.viewed = Object.fromEntries(p.viewed.map((v) => [v, {}]));
        const per = p.commits.map((c) => readOf(c));
        const counted = per.filter((x) => x.total);
        return [p.name, per, { read: counted.filter((x) => x.seen === x.total).length, total: counted.length }];
      })
    JS
    assert_equal FIXTURE['prs'].map { [it['name'], it['expect_commits'], it['expect']] }, got
  end
end
