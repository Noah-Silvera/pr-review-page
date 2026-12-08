require 'minitest/autorun'
require 'open3'
require 'json'

class PageProofRuleTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  VERDICTS = {
    'fixed' => ['Fixed', 'chip-fixed'],
    'partly' => ['Partly fixed', 'chip-partly'],
    'not_fixed' => ['Not fixed', 'chip-notfixed'],
    'looks_fixed' => ['Looks fixed · not proven', 'chip-fixed'],
    'looks_not_fixed' => ['Looks not fixed · not proven', 'chip-notfixed'],
    'checked_in_diff' => ['Checked in the diff', 'chip-gone'],
    'conflict' => ['Conflict · needs you', 'chip-conflict'],
    'cant_tell' => ["Can't tell", 'chip-gone']
  }.freeze

  def view(checks)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    source = PAGE[/^function proofView\(.*?^}$/m]
    refute_nil source, 'function proofView( not found at the start of a line'
    script = "#{source}\nconsole.log(JSON.stringify(#{JSON.generate(checks)}.map((c) => proofView(c))));"
    out, err, status = Open3.capture3('node', '-e', script)
    assert status.success?, err
    JSON.parse(out)
  end

  def test_the_page_subscribes_to_check_and_renders_the_proof_card
    assert_includes PAGE, "collection('check')"
    assert_includes PAGE, "id: 'f-proof'"
  end

  def test_every_verdict_has_its_label_and_class
    views = view(VERDICTS.keys.map { |v| { verdict: v, decided_by: ['spec'] } })
    assert_equal VERDICTS.values, views.map { |v| [v['label'], v['cls']] }
  end

  def test_decided_by_text_for_one_two_and_no_deciders
    views = view([
      { verdict: 'fixed', decided_by: ['spec'] },
      { verdict: 'looks_fixed', decided_by: ['reading'] },
      { verdict: 'fixed', decided_by: %w[spec walk] },
      { verdict: 'conflict', decided_by: %w[spec walk] },
      { verdict: 'cant_tell', decided_by: [] }
    ])
    assert_equal ['Decided by the reproduction', "Decided by Claude's reading", 'Decided by the reproduction and the walk',
                  'Reproduction and Walk disagree', 'Nothing could decide'], views.map { |v| v['decidedBy'] }
  end

  def test_rung_labels_for_none_not_needed_and_unknown
    rungs = view([{ verdict: 'fixed', decided_by: ['spec'], rungs: {
      spec: { status: 'fixed' }, walk: { status: 'not_needed' }, reading: { status: 'skipped' }
    } }, { verdict: 'cant_tell', decided_by: [], rungs: { spec: { status: 'none' } } }]).map { |v| v['rungs'] }
    assert_equal [%w[Reproduction Walk Reading], ['Fixed', 'Not needed', 'skipped']],
                 [rungs[0].map { |r| r['name'] }, rungs[0].map { |r| r['label'] }]
    assert_equal ['Not available'] * 3, rungs[1].map { |r| r['label'] }
  end
end
