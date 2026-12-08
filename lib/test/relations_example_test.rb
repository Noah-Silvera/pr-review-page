require_relative 'repro_fixture'
require_relative '../relations_command'

class RelationsExampleTest < Minitest::Test
  include ReproFixture

  EXAMPLES = File.expand_path('../../examples', __dir__)

  class StubGitHub
    def initialize(head) = @head = head

    def rest(path, **)
      return { 'merge_base_commit' => { 'sha' => 'mb1' } } if path.start_with?('compare/')

      { 'head' => { 'sha' => @head, 'ref' => 'feature' }, 'base' => { 'sha' => 'base1' } }
    end

    def rest_all(_path) = [{ 'filename' => 'src/cart.js' }, { 'filename' => 'src/total.js' }]
  end

  def setup
    setup_repro
    @head = 'h' * 40
    @dir = File.join(@tmp, 'checkout')
    { 'src/cart.js' => "import { total } from './total.js';\n\n\nexport function checkout(items) {\n  return total(items);\n  return shipping(items);\n}\n",
      'src/total.js' => "export function total(items) {\n  return items.length;\n}\n",
      'src/shipping.js' => "\n\nexport function shipping() {}\n",
      'test/total.test.js' => "import { total } from '../src/total.js';\n" }.each do |path, text|
      FileUtils.mkdir_p(File.join(@dir, File.dirname(path)))
      File.write(File.join(@dir, path), text)
    end
    FileUtils.mkdir_p(@state.dir)
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => @dir, 'mode' => 'auto', 'head_sha' => @head, 'head_ref' => 'feature'))
    cmd = [RbConfig.ruby, File.join(EXAMPLES, 'relations-from-file'), File.join(EXAMPLES, 'relations.json')]
    file = File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'relations' => { 'cmd' => cmd } } }))
  end

  def teardown = teardown_repro

  def test_the_example_feed_serves_the_example_file_through_the_relations_command
    code = nil
    capture_io { code = GenerateReviewArtifact::RelationsCommand.run([KEY], github_for: ->(_repo) { StubGitHub.new(@head) }, start: @tmp) }
    cache = JSON.parse(File.read(File.join(@state.dir, 'relations.json')))

    assert_equal 0, code
    assert_equal 'xref', cache['source']
    assert_equal [['src/cart.js', 'src/shipping.js', 'method', false], ['src/cart.js', 'src/total.js', 'import', true],
                  ['src/cart.js', 'src/total.js', 'method', true], ['test/total.test.js', 'src/total.js', 'import', true]],
                 cache['edges'].map { [it['from']['path'], it['to']['path'], it['kind'], it['sure']] }
    assert_equal "import { total } from './total.js';", cache['edges'][1]['why']
    assert_equal 0, cache['dropped']
    assert_equal %w[src/shipping.js test/total.test.js], cache['outside'].keys.sort
  end

  def test_the_example_feed_names_itself_by_its_file
    out, = Open3.capture2(RbConfig.ruby, File.join(EXAMPLES, 'relations-from-file'), File.join(EXAMPLES, 'relations.json'), '--identity')

    assert_match(/\Arelations-from-file [0-9a-f]{16}\n\z/, out)
  end
end
