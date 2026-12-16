require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'open3'
require 'rbconfig'
require_relative '../from_code_review'
require_relative '../github'

class FromCodeReviewTest < Minitest::Test
  C1 = '1' * 40
  C2 = '2' * 40
  OLD = '0' * 40

  class Gh
    def rest(path, **)
      case path
      when 'pulls/7' then { 'head' => { 'sha' => C2 } }
      when "commits/#{C1}" then { 'files' => [{ 'filename' => 'a.rb' }] }
      when "commits/#{C2}" then { 'files' => [{ 'filename' => 'b.rb' }] }
      end
    end

    def rest_all(_path) = [{ 'sha' => C1 }, { 'sha' => C2 }]
  end

  def report(**item)
    { 'findings' => [{ 'file' => 'b.rb', 'line' => 3, 'short_summary' => 'Total is off', 'summary' => 'It adds twice.',
                       'failure_scenario' => 'cart of 2 shows 4', 'verdict' => 'CONFIRMED', 'category' => 'correctness' }.merge(item.transform_keys(&:to_s))] }
  end

  def build(rep = report, blame: ->(_h, _f, _l) { C2 }, tag: 'non-blocking')
    GenerateReviewArtifact::FromCodeReview.new(Gh.new, rep, repo: 'acme/shop', number: 7, tag:, blamer: blame).run
  end

  def test_maps_the_reported_fields
    f = build['findings'].first

    assert_equal({ 'id' => 'f1', 'commit' => C2, 'label' => 'issue', 'tag' => 'non-blocking', 'confidence' => 'verified', 'file' => 'b.rb',
                   'line' => 3, 'subject' => 'Total is off', 'explanation' => "It adds twice.\n\n**Failure scenario:** cart of 2 shows 4", 'behavior_claim' => true }, f)
    assert_equal({ 'repo' => 'acme/shop', 'number' => 7 }, build['pr'])
  end

  def test_a_bare_array_report_converts_like_the_same_items_wrapped
    assert_equal build, build(report['findings'])
  end

  def test_a_report_of_another_shape_is_refused_naming_both_accepted_shapes
    ['a string', 3, { 'items' => [] }, { 'findings' => 'f1' }].each do |shape|
      error = assert_raises(GenerateReviewArtifact::FromCodeReview::Refused) { build(shape) }

      assert_match(/a JSON array of findings, or an object with a "findings" array/, error.message, shape.inspect)
    end
  end

  def test_unconfirmed_is_plausible_and_other_categories_are_suggestions
    f = build(report(verdict: 'PLAUSIBLE', category: 'simplification'))['findings'].first

    assert_equal %w[plausible suggestion], f.values_at('confidence', 'label')
    assert_equal false, f['behavior_claim']
  end

  def test_a_line_older_than_the_pr_falls_back_to_the_last_commit_touching_the_file
    assert_equal C1, build(report(file: 'a.rb'), blame: ->(*) { OLD })['findings'].first['commit']
  end

  def test_a_failed_blame_with_an_untouched_file_uses_the_last_commit
    assert_equal C2, build(report(file: 'z.rb'), blame: ->(*) { nil })['findings'].first['commit']
  end

  def run!(*command)
    out, err, status = Open3.capture3(*command)
    assert status.success?, err
    out
  end

  def jj_workspace(root)
    run!('jj', 'git', 'init', '--no-colocate', root)
    ["a\nb\n", "a\nb\nc\n"].map do |text|
      File.write(File.join(root, 'f.rb'), text)
      run!('jj', '-R', root, 'commit', '-m', 'c')
      run!('jj', '-R', root, 'log', '--no-graph', '-r', '@-', '-T', 'commit_id')
    end
  end

  def blame_in(root, head, line, path: ENV.fetch('PATH'))
    script = 'print GenerateReviewArtifact::FromCodeReview.blame(*ARGV.first(2), ARGV.last.to_i).inspect'
    out, err, status = Open3.capture3({ 'PATH' => path }, RbConfig.ruby, '-r', File.expand_path('../from_code_review', __dir__), '-e', script,
                                      head, 'f.rb', line.to_s, chdir: root)
    assert status.success?, err
    out
  end

  def test_blame_in_a_jj_workspace_without_git_reads_each_line_commit_from_jj
    skip 'jj is not installed' unless system('jj', '--version', out: File::NULL, err: File::NULL)
    Dir.mktmpdir do |dir|
      first, second = jj_workspace(dir)

      assert_equal [first.inspect, second.inspect], [blame_in(dir, second, 2), blame_in(dir, second, 3)]
    end
  end

  def test_blame_without_git_or_jj_answering_is_nil
    skip 'jj is not installed' unless system('jj', '--version', out: File::NULL, err: File::NULL)
    Dir.mktmpdir do |dir|
      _first, second = jj_workspace(dir)
      bin = File.join(dir, 'bin')
      Dir.mkdir(bin)
      git = ENV.fetch('PATH').split(File::PATH_SEPARATOR).map { File.join(it, 'git') }.find { File.executable?(it) }
      File.symlink(git, File.join(bin, 'git'))

      assert_equal 'nil', blame_in(dir, second, 2, path: bin)
    end
  end

  def test_a_missing_line_is_refused
    error = assert_raises(GenerateReviewArtifact::FromCodeReview::Refused) { build(report(line: nil)) }

    assert_match(/line must be a positive integer/, error.message)
  end

  def test_the_chosen_tag_is_used
    assert_equal 'blocking', build(tag: 'blocking')['findings'].first['tag']
  end

  def test_run_writes_the_file
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'in.json'), JSON.generate(report))
      gh = Gh.new
      out = File.join(dir, 'f.json')
      capture_io { GenerateReviewArtifact::FromCodeReview.run(%W[--input #{dir}/in.json --repo acme/shop --pr 7 --out #{out}], github_for: ->(_) { gh }) }

      assert_equal 1, JSON.parse(File.read(out))['findings'].size
    end
  end

  def test_run_warns_how_many_findings_came_without_a_verdict
    item = report['findings'].first
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'in.json'), JSON.generate([item, item.except('verdict'), item.merge('verdict' => '')]))
      out, err = capture_io { GenerateReviewArtifact::FromCodeReview.run(%W[--input #{dir}/in.json --repo acme/shop --pr 7 --out #{dir}/f.json], github_for: ->(_) { Gh.new }) }

      assert_equal "3 findings written to #{dir}/f.json\n", out
      assert_equal "warning: 2 of 3 findings had no verdict and are marked plausible; check each against the code and set confidence to verified where it holds\n", err
    end
  end

  def test_run_says_nothing_more_when_every_finding_has_a_verdict
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'in.json'), JSON.generate(report))
      _out, err = capture_io { GenerateReviewArtifact::FromCodeReview.run(%W[--input #{dir}/in.json --repo acme/shop --pr 7 --out #{dir}/f.json], github_for: ->(_) { Gh.new }) }

      assert_empty err
    end
  end
end
