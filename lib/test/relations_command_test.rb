require_relative 'repro_fixture'
require_relative '../relations_command'

class RelationsCommandTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Relations = GenerateReviewArtifact::RelationsCommand

  class StubGitHub
    def initialize(head) = (@head = head)

    def rest(path, **)
      return { 'merge_base_commit' => { 'sha' => 'mb1' } } if path.start_with?('compare/')

      { 'head' => { 'sha' => @head, 'ref' => 'feature' }, 'base' => { 'sha' => 'base1' } }
    end

    def rest_all(_path) = [{ 'filename' => 'app/a.rb' }]
  end

  PAYLOAD = {
    'stats' => { 'walk_errors' => 2, 'plugins' => %w[rails] },
    'edges' => [
      { 'from' => { 'path' => 'app/a.rb', 'line' => 1, 'col' => 0, 'end_col' => 3, 'symbol' => 'x' }, 'to' => { 'path' => 'app/b.rb', 'line' => 4 }, 'via' => 'index', 'kind' => 'call' },
      { 'from' => { 'path' => 'app/a.rb', 'line' => 2, 'col' => 0, 'end_col' => 3, 'symbol' => 'y' }, 'to' => { 'path' => 'app/b.rb', 'line' => 6 }, 'via' => 'index', 'kind' => 'call' },
      { 'from' => { 'path' => 'app/a.rb', 'line' => 2, 'col' => 0, 'end_col' => 3, 'symbol' => 'y' }, 'to' => { 'path' => 'app/c.rb', 'line' => 6 }, 'via' => 'index', 'kind' => 'strange' }
    ]
  }.freeze

  def setup
    setup_repro
    @head = 'h' * 40
    @dir = File.join(@tmp, 'checkout')
    FileUtils.mkdir_p(File.join(@dir, 'app'))
    File.write(File.join(@dir, 'app', 'a.rb'), "first line\n  second line  \n")
    @runs = File.join(@tmp, 'runs')
    @env_file = File.join(@tmp, 'env.json')
    @ok = exe('ok.rb', <<~'RUBY')
      require 'json'
      File.write(ARGV.last, PAYLOAD_JSON)
      File.write(ENV_FILE, JSON.generate(ENV.to_h))
      File.write(RUNS, "x", mode: 'a')
    RUBY
    @sleeper = exe('sleeper.rb', "File.write(RUNS, 'x', mode: 'a')\nsleep 30\n")
    @failer = exe('failer.rb', "warn 'first'\nwarn 'boom happened'\nwarn ''\nexit 2\n")
    @plugin_failer = exe('plugin_failer.rb', "warn 'rubydex-xref: plugin config raised in scan: boom'\nwarn '  at lib/x.rb:3'\nexit 1\n")
    @garbage = exe('garbage.rb', "File.write(ARGV.last, 'not json')\n")
    write_record
  end

  def teardown = teardown_repro

  def exe(name, body)
    path = File.join(@tmp, name)
    header = "RUNS = #{@runs.inspect}\nENV_FILE = #{@env_file.inspect}\nPAYLOAD_JSON = #{JSON.generate(PAYLOAD).inspect}\n"
    File.write(path, header + body)
    path
  end

  def write_record(head: @head, dir: @dir)
    FileUtils.mkdir_p(@state.dir)
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => dir, 'mode' => 'auto', 'head_sha' => head, 'head_ref' => 'feature'))
  end

  def configure(**relations)
    file = File.join(ENV['XDG_CONFIG_HOME'], 'framework-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'relations' => relations.transform_keys(&:to_s) } }))
  end

  def relate(*extra, sha: @head)
    out = nil
    err = nil
    code = nil
    out, err = capture_io { code = Relations.run([KEY, *extra], github_for: ->(_repo) { StubGitHub.new(sha) }, start: @tmp) }
    [code, out, err]
  end

  def cache = JSON.parse(File.read(File.join(@state.dir, 'relations.json')))

  def runs = File.exist?(@runs) ? File.read(@runs).size : 0

  def test_refuses_without_an_exe
    error = assert_raises(Refused) { relate }

    assert_match(/relations\.exe is not set/, error.message)
  end

  def test_refuses_without_a_checkout
    configure(exe: @ok)
    FileUtils.rm_f(File.join(@state.dir, 'checkout.json'))

    assert_match(/run checkout up first/, assert_raises(Refused) { relate }.message)
  end

  def test_refuses_when_the_checkout_directory_is_gone
    configure(exe: @ok)
    write_record(dir: File.join(@tmp, 'gone'))

    assert_match(/run checkout up first/, assert_raises(Refused) { relate }.message)
  end

  def test_refuses_on_a_head_mismatch
    configure(exe: @ok)
    other = 'o' * 40

    error = assert_raises(Refused) { relate(sha: other) }

    assert_includes error.message, @head
    assert_includes error.message, other
  end

  def test_success_writes_the_folded_cache
    configure(exe: @ok, ruby: RbConfig.ruby)

    code, out, = relate
    data = cache

    assert_equal 0, code
    assert_equal "#{File.join(@state.dir, 'relations.json')}\n", out
    assert_equal [2, 'xref', @head, 'mb1', 2, %w[rails], { 'strange' => 1 }], data.values_at('version', 'source', 'head_sha', 'merge_base', 'walk_errors', 'plugins', 'unmapped')
    assert_match(/\A[0-9a-f]{64}\z/, data['digest'])
    assert_match(/\A\d{4}-\d\d-\d\dT.*Z\z/, data['built_at'])
    assert_equal [{ 'from' => { 'path' => 'app/a.rb', 'line' => 1 }, 'to' => { 'path' => 'app/b.rb', 'line' => 4 }, 'kind' => 'method', 'why' => 'first line', 'sure' => true, 'count' => 2 }], data['edges']
    assert_equal [], Dir.glob("#{@state.dir}/relations.json.*")
  end

  def test_a_second_run_is_a_cache_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate

    code, out, = relate

    assert_equal 0, code
    assert_equal "#{File.join(@state.dir, 'relations.json')}\n", out
    assert_equal 1, runs
  end

  def test_a_version_1_cache_with_a_matching_key_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    path = File.join(@state.dir, 'relations.json')
    File.write(path, JSON.generate(cache.merge('version' => 1)))
    relate

    assert_equal 2, runs
    assert_equal 2, cache['version']
  end

  def test_force_runs_again
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    relate('--force')

    assert_equal 2, runs
  end

  def test_a_changed_rules_file_changes_the_digest_and_reruns
    rules = File.join(@tmp, 'rules.rb')
    File.write(rules, 'one')
    configure(exe: @ok, ruby: RbConfig.ruby, rules: [rules])
    relate
    first = cache['digest']
    File.write(rules, 'two')
    relate

    assert_equal 2, runs
    refute_equal first, cache['digest']
  end

  def test_the_child_environment_is_scrubbed
    configure(exe: @ok, ruby: RbConfig.ruby, gem_path: '/some/gems')
    saved = ENV.to_h.slice('RUBYOPT', 'RUBYLIB', 'GEM_HOME')
    ENV['RUBYOPT'] = '-W0'
    ENV['RUBYLIB'] = '/nowhere'
    ENV['GEM_HOME'] = '/nowhere'
    relate
    child = JSON.parse(File.read(@env_file))

    %w[RUBYOPT RUBYLIB GEM_HOME].each { refute child.key?(it), it }
    assert_equal '/some/gems', child['GEM_PATH']
    assert_equal ENV['PATH'], child['PATH']
  ensure
    %w[RUBYOPT RUBYLIB GEM_HOME].each { ENV.delete(it) }
    saved.each { |key, value| ENV[key] = value }
  end

  def test_a_timeout_writes_a_failed_record
    configure(exe: @sleeper, ruby: RbConfig.ruby, timeout: 1)

    code, _out, err = relate
    data = cache

    assert_equal 1, code
    assert_equal "timed out after 1 s\n", err
    assert_equal ['failed', 'timed out after 1 s', @head, 'mb1'], data.values_at('source', 'reason', 'head_sha', 'merge_base')
    assert_nil data['edges']
  end

  def test_a_non_zero_exit_writes_the_last_stderr_line_and_status
    configure(exe: @failer, ruby: RbConfig.ruby)

    code, _out, err = relate

    assert_equal 1, code
    assert_equal "boom happened (exit 2)\n", err
    assert_equal 'failed', cache['source']
  end

  def test_an_analyser_error_reports_its_own_message_not_the_backtrace_line
    configure(exe: @plugin_failer, ruby: RbConfig.ruby)

    code, _out, err = relate

    assert_equal 1, code
    assert_equal "rubydex-xref: plugin config raised in scan: boom (exit 1)\n", err
  end

  def test_unparseable_output_is_a_failure_and_a_failure_is_not_cached
    configure(exe: @garbage, ruby: RbConfig.ruby)

    assert_equal 1, relate.first
    assert_equal 'output was not valid JSON', cache['reason']
    configure(exe: @ok, ruby: RbConfig.ruby)

    assert_equal 0, relate.first
    assert_equal 'xref', cache['source']
  end

  def test_a_missing_exe_is_a_failure
    configure(exe: File.join(@tmp, 'nope.rb'), ruby: RbConfig.ruby)

    assert_equal 1, relate.first
    assert_match(/does not exist/, cache['reason'])
  end

  def payload_exe(targets)
    edges = targets.flat_map do |file, kinds|
      kinds.map { |kind| { 'from' => { 'path' => 'app/a.rb', 'line' => 1 }, 'to' => { 'path' => file, 'line' => 1 }, 'via' => 'index', 'kind' => kind } }
    end
    path = File.join(@tmp, "payload#{rand(1_000_000)}.rb")
    File.write(path, "require 'json'\nFile.write(ARGV.last, #{JSON.generate('stats' => {}, 'edges' => edges).inspect})\n")
    path
  end

  def outside_files = Dir.children(File.join(@state.dir, 'related-files')).sort

  def test_files_outside_the_pr_are_written_and_named_by_content
    File.write(File.join(@dir, 'app', 'b.rb'), "class B\nend\n")
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    name = "rel-#{Digest::SHA256.hexdigest("class B\nend\n")[0, 16]}.txt"

    assert_equal({ 'app/b.rb' => name }, cache['outside'])
    assert_equal [name], outside_files
    assert_equal "class B\nend\n", File.read(File.join(@state.dir, 'related-files', name))
  end

  def test_changed_and_unreadable_files_are_not_outside_files
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate

    assert_equal({}, cache['outside'])
    assert_equal [], outside_files
  end

  def test_a_file_over_the_per_file_cap_is_skipped
    File.write(File.join(@dir, 'app', 'big.rb'), 'x' * 400_001)
    File.write(File.join(@dir, 'app', 'ok.rb'), 'x' * 400_000)
    configure(exe: payload_exe([['app/big.rb', %w[call]], ['app/ok.rb', %w[call]]]), ruby: RbConfig.ruby)
    relate

    assert_equal ['app/ok.rb'], cache['outside'].keys
  end

  def test_the_total_cap_stops_at_the_most_referenced_files_first
    names = (1..31).map { format('app/f%02d.rb', it) }
    names.each_with_index { |file, i| File.write(File.join(@dir, file), "#{'x' * 398_990}#{format('%010d', i)}") }
    targets = names.each_with_index.map { |file, i| [file, i == 30 ? %w[call ruby.const] : %w[call]] }
    configure(exe: payload_exe(targets), ruby: RbConfig.ruby)
    relate
    kept = cache['outside'].keys

    assert_equal 30, kept.size
    assert_includes kept, 'app/f31.rb'
    assert_equal 'app/f31.rb', kept.first
    refute_includes kept, 'app/f30.rb'
  end

  def test_a_cache_without_outside_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    path = File.join(@state.dir, 'relations.json')
    File.write(path, JSON.generate(cache.except('outside')))
    relate

    assert_equal 2, runs
    assert cache.key?('outside')
  end

  def test_a_rerun_replaces_the_related_files
    File.write(File.join(@dir, 'app', 'b.rb'), 'one')
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    first = outside_files
    File.write(File.join(@dir, 'app', 'b.rb'), 'two')
    relate('--force')

    refute_equal first, outside_files
    assert_equal 1, outside_files.size
    assert_equal [], Dir.glob("#{@state.dir}/related-files-*")
  end
end
