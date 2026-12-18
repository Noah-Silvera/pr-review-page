require 'minitest/autorun'
require 'open3'
require 'json'

class PageKindTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    functions = %w[kindIcon initial generated].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[GENERATED].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_each_kind_gets_the_mocks_icon_and_blocking_beats_the_kind
    kinds = [%w[issue], %w[suggestion], %w[nitpick], %w[question], %w[thought], %w[praise], %w[chore], %w[commit], ['ask'], [nil]]
    got = node("#{JSON.generate(kinds.map(&:first))}.map((k) => kindIcon(k, false))")
    assert_equal %w[issue bulb nit question nit praise nit nit ask nit], got
    assert_equal %w[blocking blocking ask], node("[kindIcon('suggestion', true), kindIcon(null, true), kindIcon('ask', true)]")
  end

  def test_an_avatar_shows_the_logins_first_letter
    assert_equal %w[F D ?], node("[initial('filippoliverani'), initial('_davide'), initial('')]")
  end

  def test_generated_files_are_known_by_path
    paths = ['spec/fixtures/vcr_cassettes/prismic/fetch.yml', 'spec/cassettes/a.yml', 'Gemfile.lock', 'yarn.lock',
             'db/schema.rb', 'db/structure.sql', 'app/assets/vendor/x.min.js', 'app/models/foo.rb', 'spec/models/schema_spec.rb']
    assert_equal [true, true, true, true, true, true, true, false, false], node("#{JSON.generate(paths)}.map(generated)")
  end

  def test_the_lists_use_icons_and_avatars_not_dots
    refute_includes PAGE, 'kindDot'
    refute_includes PAGE, "class: `dot "
    assert_includes PAGE, '`${generatedReason(file.path)} · not counted`'
  end
end
