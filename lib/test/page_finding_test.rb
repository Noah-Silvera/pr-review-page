require 'minitest/autorun'
require 'open3'
require 'json'

class PageFindingTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    functions = %w[kindIcon findingChips].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[LABEL_CLS CONFIDENCE].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
    [*consts, *functions].join("\n")
  end

  def node(expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def chips(finding)
    node("findingChips(#{JSON.generate(finding)}).map((c) => [c.text, c.cls, c.icon])")
  end

  def test_the_chips_read_label_tag_confidence_then_finalized
    got = chips('label' => 'suggestion', 'tag' => 'non-blocking', 'confidence' => 'verified', 'finalized' => true)
    assert_equal [['Suggestion', 'accent', 'bulb'], ['Non-blocking', '', nil], ['Verified', 'ok', 'check'], ['Finalized', 'ok', 'finalized']], got
  end

  def test_a_blocking_tag_is_marked_and_a_plausible_finding_has_no_check
    got = chips('label' => 'issue', 'tag' => 'blocking', 'confidence' => 'plausible')
    assert_equal [['Issue', 'del', 'issue'], ['Blocking', 'del', 'blocking'], ['Plausible', '', nil]], got
  end

  def test_a_comment_with_no_label_tag_or_confidence_has_one_chip
    assert_equal [['Comment', '', 'nit']], chips('source' => 'github')
  end

  def test_the_finding_page_keeps_the_fields_behind_edit_details
    assert_includes PAGE, "'Edit details'"
    assert_includes PAGE, 'S.detailsOpen = e.target.open'
    refute_includes PAGE, 'S.fieldsOpen'
  end
end
