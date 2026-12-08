require 'minitest/autorun'
require 'open3'
require 'json'

class PageRunnerReproductionTest < Minitest::Test
  PAGE = File.read(File.expand_path('../page/index.html', __dir__))

  def extract = %w[runnerRecord reproRecords reproductionsOf].map { |name| PAGE[/^const #{name} = .*$/] or flunk "const #{name} not found" }.join("\n")

  def evaluate(state, expression)
    skip 'node is not installed' unless system('command -v node > /dev/null 2>&1')
    out, err, status = Open3.capture3('node', '-e', "const S = #{JSON.generate(state)};\n#{extract}\nconsole.log(JSON.stringify(#{expression}));")
    assert status.success?, err
    JSON.parse(out)
  end

  def runner_doc(finding, verdict = 'reproduced')
    { 'finding' => finding, 'name' => 'runner', 'title' => 'spec/a_spec.rb', 'verdict' => verdict, 'command' => 'bin/rspec spec/a_spec.rb', 'at' => 'then',
      'files' => [{ 'path' => 'spec/a_spec.rb', 'text' => "it {}\n" }], 'runner' => { 'subject' => 'c' * 40, 'published' => [{ 'sha' => 'd' * 40 }] } }
  end

  def state
    { 'reproDocs' => { 'f1' => { 'finding' => 'f1', 'verdict' => 'not_attempted' }, 'f2' => { 'finding' => 'f2', 'verdict' => 'not_attempted' } },
      'reproduction' => { 'f2-runner' => runner_doc('f2'), 'f2-walk' => { 'finding' => 'f2', 'name' => 'walk', 'verdict' => 'reproduced' } } }
  end

  def test_a_runner_doc_reads_as_the_record_the_card_draws_and_wins_over_an_old_repro_doc
    records = evaluate(state, 'reproRecords()')

    assert_equal 'not_attempted', records['f1']['verdict']
    assert_equal ['reproduced', "it {}\n", 'bin/rspec spec/a_spec.rb', 'c' * 40, 'd' * 40],
                 records['f2'].values_at('verdict', 'spec_text', 'display_command', 'subject').push(records['f2']['published'][0]['sha'])
  end

  def test_the_finding_s_reproduction_list_leaves_the_runner_doc_to_its_card
    assert_equal %w[walk], evaluate(state, "reproductionsOf({ id: 'f2' }).map((r) => r.name)")
  end
end
