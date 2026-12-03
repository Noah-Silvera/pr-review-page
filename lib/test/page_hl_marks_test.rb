require 'minitest/autorun'
require 'open3'
require 'json'

class PageHlMarksTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def marks(setup, call)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    source = [PAGE[/^const LANG_BY_EXT = .*$/], 'const HL = [], HL_IDS = new Map();',
              *%w[langOf hlMark].map { |name| PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line" }].join("\n")
    out, err, status = Open3.capture3('node', '-e', "#{source}\n#{setup}\nconsole.log(JSON.stringify(#{call}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def test_two_contexts_for_the_same_file_share_an_id
    ids = marks("const a = { commit: 'c1', key: 'k1', path: 'a.rb', text: 'x', patch: 'p' }, b = { commit: 'c1', key: 'k2', path: 'a.rb', text: 'x', patch: 'p' };", "[hlMark(a, 'n', 1), hlMark(b, 'n', 1)]")
    assert_equal ids.first, ids.last
  end

  def test_a_different_text_for_the_same_path_gets_a_new_id
    ids = marks("const a = { commit: 'c1', key: 'k1', path: 'a.rb', text: 'x', patch: 'p' }, b = { commit: 'c1', key: 'k1', path: 'a.rb', text: 'y', patch: 'p' };", "[hlMark(a, 'n', 1), hlMark(b, 'n', 1)]")
    refute_equal ids.first, ids.last
  end
end
