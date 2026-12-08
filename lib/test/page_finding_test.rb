require 'minitest/autorun'
require 'open3'
require 'json'

class PageFindingTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract
    functions = %w[kindIcon findingChips plainLine firstSentence findingRows reproWhy].map do |name|
      PAGE[/^function #{name}\(.*?^}$/m] or flunk "function #{name}( not found at the start of a line"
    end
    consts = %w[LABEL_CLS CONFIDENCE isRemoval levelName].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }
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

  def rows(finding, repro: nil, skipped: nil, reproductions: [])
    node("findingRows(#{JSON.generate(finding)}, #{JSON.generate(repro)}, #{JSON.generate(skipped)}, #{JSON.generate(reproductions)}).map((r) => [r.key, r.label, r.text])")
  end

  def test_the_rows_read_reproduction_then_root_cause_in_one_sentence_each
    finding = { 'label' => 'issue', 'impact' => "Shoppers see the old price. The cache keeps it for an hour.",
                'root_cause' => "The [touch chain](https://github.com/o/r/blob/abc/a.rb) stops at Variant. Nothing touches Product.",
                'root_cause_basis' => 'traced', 'reproduction_steps' => '1. Visit the product page' }
    got = rows(finding, repro: { 'verdict' => 'reproduced', 'level' => 'system' })
    assert_equal [['repro', 'Reproduction', 'Reproduced · system spec'],
                  ['cause', 'Root cause', 'Traced · The touch chain stops at Variant.']], got
  end

  def test_an_empty_field_leaves_its_row_out
    assert_equal [['repro', 'Reproduction', 'Not recorded']], rows({ 'label' => 'issue' })
    assert_equal [['repro', 'Reproduction', 'Not recorded']], rows({ 'label' => 'praise' })
    assert_empty rows({ 'source' => 'github', 'impact' => 'x', 'root_cause' => 'y' })
  end

  def test_the_reproduction_row_says_how_the_finding_was_checked
    line = ->(finding, **opts) { rows({ 'label' => 'praise' }.merge(finding), **opts).to_h { |k, _, text| [k, text] }['repro'] }
    assert_equal 'Walked on the review app · seen', line.({ 'steps_walk' => { 'result' => 'seen' }, 'reproduction_steps' => 'x' })
    assert_equal 'Steps written', line.({ 'reproduction_steps' => '1. Visit /cart' })
    assert_equal 'Not attempted · static review', line.({}, skipped: 'static review')
    assert_equal 'Not attempted · needs a browser', line.({}, repro: { 'verdict' => 'not_attempted', 'reason' => 'needs a browser' })
    assert_equal 'Not reproduced · request spec', line.({ 'steps_walk' => { 'result' => 'seen' } }, repro: { 'verdict' => 'not_reproduced', 'level' => 'request' })
  end

  def test_the_reproduction_row_reads_the_reproductions_that_ran
    walk = { 'name' => 'walk', 'title' => 'Walked the reproduction steps on the review app', 'verdict' => 'reproduced' }
    script = { 'name' => 'script', 'title' => 'Ran the checkout script', 'verdict' => 'not_reproduced' }
    skipped = { 'name' => 'app', 'title' => 'Not run', 'verdict' => 'not_attempted', 'reason' => 'no app' }
    line = ->(list) { rows({ 'label' => 'issue', 'reproduction_steps' => 'x' }, reproductions: list).first.last }

    assert_equal 'Reproduced · Walked the reproduction steps on the review app (+1 more)', line.([script, walk, skipped])
    assert_equal 'Not reproduced · Ran the checkout script', line.([script])
    assert_equal 'Steps written', line.([skipped])
  end

  def test_a_proven_root_cause_backed_by_a_reproduction_has_evidence
    got = rows({ 'label' => 'praise', 'root_cause' => 'It is cached.', 'root_cause_basis' => 'proven' }, reproductions: [{ 'name' => 'walk', 'title' => 'Walked', 'verdict' => 'reproduced' }])
    assert_equal ['cause', 'Root cause', 'Proven · It is cached.'], got.last
  end

  def test_a_proven_root_cause_without_evidence_says_so
    got = rows({ 'label' => 'praise', 'root_cause' => 'It is cached.', 'root_cause_basis' => 'proven' })
    assert_equal ['cause', 'Root cause', 'Proven, no evidence here · It is cached.'], got.last
  end

  def test_the_finding_page_keeps_the_fields_behind_edit_details
    assert_includes PAGE, "'Edit details'"
    assert_includes PAGE, "foldToggle('details')"
    refute_includes PAGE, 'S.fieldsOpen'
  end

  def test_the_cards_became_rows
    refute_includes PAGE, 'explainCard'
    refute_includes PAGE, 'impactCard'
    assert_includes PAGE, "'aria-expanded': String(open)"
  end

  def test_a_github_thread_reads_as_messages_with_the_reply_as_the_last_one
    message = PAGE[/^function threadMessage\(.*?^}$/m] or flunk 'function threadMessage( not found at the start of a line'
    assert_includes message, 'avatar('
    assert_includes message, 'fmtTime(when)'
    assert_includes PAGE, "'reply, not posted yet'"
    assert_includes PAGE, 'Nothing reaches GitHub until you post your review.'
    refute_includes PAGE, 'reply-box'
  end
end
