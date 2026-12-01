require_relative 'repro_fixture'
require_relative '../relations_command'

class RelationsCommandTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Relations = GenerateReviewArtifact::RelationsCommand

  class StubGitHub
    def initialize(head, files = [{ 'filename' => 'app/a.rb' }])
      @head = head
      @files = files
    end

    def rest(path, **)
      return { 'merge_base_commit' => { 'sha' => 'mb1' } } if path.start_with?('compare/')

      { 'head' => { 'sha' => @head, 'ref' => 'feature' }, 'base' => { 'sha' => 'base1' } }
    end

    def rest_all(_path) = @files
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

  def relate(*extra, sha: @head, files: nil)
    out = nil
    err = nil
    code = nil
    out, err = capture_io { code = Relations.run([KEY, *extra], github_for: ->(_repo) { (files ? StubGitHub.new(sha, files) : StubGitHub.new(sha)) }, start: @tmp) }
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
    assert_equal [3, 'xref', @head, 'mb1', 2, %w[rails], { 'strange' => 1 }], data.values_at('version', 'source', 'head_sha', 'merge_base', 'walk_errors', 'plugins', 'unmapped')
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

  def test_a_version_2_cache_with_a_matching_key_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    File.write(File.join(@state.dir, 'relations.json'), JSON.generate(cache.merge('version' => 2)))
    relate

    assert_equal 2, runs
    assert_equal 3, cache['version']
  end

  def test_a_version_1_cache_with_a_matching_key_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    path = File.join(@state.dir, 'relations.json')
    File.write(path, JSON.generate(cache.merge('version' => 1)))
    relate

    assert_equal 2, runs
    assert_equal 3, cache['version']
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

  def analyser_root(name, gemspec: true)
    root = File.join(@tmp, name)
    FileUtils.mkdir_p([File.join(root, 'exe'), File.join(root, 'lib')])
    File.write(File.join(root, "#{name}.gemspec"), 'spec') if gemspec
    File.write(File.join(root, 'lib', 'x.rb'), 'one')
    File.write(File.join(root, 'README.md'), 'one')
    File.write(File.join(root, 'exe', name), File.read(@ok))
    root
  end

  def test_a_changed_analyser_source_file_changes_the_digest_and_reruns
    root = analyser_root('xref')
    configure(exe: File.join(root, 'exe', 'xref'), ruby: RbConfig.ruby)
    relate
    first = cache['digest']
    File.write(File.join(root, 'lib', 'x.rb'), 'two')
    relate

    assert_equal 2, runs
    refute_equal first, cache['digest']
  end

  def test_a_changed_plugin_file_changes_the_digest_and_reruns
    plugin = analyser_root('plug')
    configure(exe: @ok, ruby: RbConfig.ruby, plugin_paths: [plugin])
    relate
    first = cache['digest']
    File.write(File.join(plugin, 'lib', 'x.rb'), 'two')
    relate

    assert_equal 2, runs
    refute_equal first, cache['digest']
  end

  def test_files_outside_lib_exe_and_bin_do_not_change_the_digest
    root = analyser_root('xref')
    configure(exe: File.join(root, 'exe', 'xref'), ruby: RbConfig.ruby)
    relate
    File.write(File.join(root, 'README.md'), 'two')
    relate

    assert_equal 1, runs
  end

  def test_a_root_without_a_gemspec_or_package_json_is_not_walked
    root = analyser_root('xref', gemspec: false)
    exe = File.join(root, 'exe', 'xref')
    configure(exe: exe, ruby: RbConfig.ruby)
    relate
    File.write(File.join(root, 'lib', 'x.rb'), 'two')
    relate

    assert_equal 1, runs

    File.write(exe, "#{File.read(exe)}\n# changed\n")
    relate

    assert_equal 2, runs
  end

  def test_a_new_gem_version_on_gem_path_changes_the_digest_and_reruns
    gems = File.join(@tmp, 'gemhome')
    FileUtils.mkdir_p(File.join(gems, 'gems', 'rubydex-0.1.0'))
    configure(exe: @ok, ruby: RbConfig.ruby, gem_path: gems)
    relate
    File.rename(File.join(gems, 'gems', 'rubydex-0.1.0'), File.join(gems, 'gems', 'rubydex-0.2.0'))
    relate

    assert_equal 2, runs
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

  def js_exe(name, body)
    dir = File.join(@tmp, "jsx#{rand(1_000_000)}", 'bin')
    FileUtils.mkdir_p(dir)
    path = File.join(dir, name)
    File.write(path, "RUNS = #{@runs.inspect}\nFILE = ARGV[0]\nOUT = ARGV[1]\nrequire 'json'\nFile.write(RUNS, 'j', mode: 'a')\n#{body}")
    path
  end

  def js_edge = { 'from' => { 'path' => 'app/a.rb', 'line' => 2, 'col' => 0, 'end_col' => 3, 'symbol' => 'i' }, 'to' => { 'path' => 'app/j.js', 'line' => 1 }, 'via' => 'index', 'kind' => 'js.import' }

  def js_ok(errors: [])
    js_exe('ok.mjs', "File.write(OUT, JSON.generate('tool' => 'js-xref', 'edges' => [#{js_edge.inspect}], 'stats' => {}, 'errors' => #{errors.inspect}))\n")
  end

  def js_configure(js, **extra) = configure(exe: @ok, ruby: RbConfig.ruby, js_exe: js, node: RbConfig.ruby, **extra)

  def js_runs = File.exist?(@runs) ? File.read(@runs).count('j') : 0

  def test_js_unset_records_off
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate

    assert_equal({ 'source' => 'off' }, cache['js'])
    assert_equal 1, cache['edges'].size
  end

  def test_js_edges_are_folded
    js_configure(js_ok)

    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'js-xref', 'edges' => 1, 'manifest_dropped' => 0 }, cache['js'])
    assert_includes cache['edges'].map { it.values_at('from', 'to', 'kind').then { |f, t, k| [f['path'], t['path'], k] } }, %w[app/a.rb app/j.js import]
  end

  def manifest_edge(line) = js_edge.merge('to' => { 'path' => 'package.json', 'line' => line })

  def js_with_edges(*edges)
    js_exe('edges.mjs', "File.write(OUT, JSON.generate('tool' => 'js-xref', 'edges' => #{edges.inspect}, 'stats' => {}, 'errors' => []))\n")
  end

  def folded_pairs = cache['edges'].map { [it['from']['path'], it['to']['path'], it['kind']] }

  def test_added_lines_reads_the_new_side_of_each_hunk
    patch = "@@ -1,3 +1,4 @@\n a\n-b\n+c\n+d\n e\n\\ No newline at end of file\n@@ -10,2 +11,3 @@ ctx\n x\n+y\n z\n"

    assert_equal Set[2, 3, 12], Relations.added_lines(patch)
    assert_equal Set.new, Relations.added_lines(nil)
  end

  def test_a_manifest_import_is_kept_only_on_an_added_line
    js_configure(js_with_edges(manifest_edge(26), manifest_edge(28)))
    files = [{ 'filename' => 'app/a.rb' }, { 'filename' => 'package.json', 'patch' => "@@ -25,2 +25,3 @@\n a\n+b\n c\n" }]

    relate(files:)

    assert_includes folded_pairs, %w[app/a.rb package.json import]
    assert_equal 1, cache['edges'].count { it['to']['path'] == 'package.json' }
    assert_equal 1, cache['js']['manifest_dropped']
    assert_equal 2, cache['js']['edges']
  end

  def test_a_manifest_import_is_dropped_when_package_json_is_not_in_the_pr
    js_configure(js_with_edges(manifest_edge(26)))

    relate

    refute_includes folded_pairs.map { it[1] }, 'package.json'
    assert_equal 1, cache['js']['manifest_dropped']
  end

  def test_an_import_of_another_file_is_not_dropped
    js_configure(js_with_edges(js_edge))

    relate

    assert_includes folded_pairs, %w[app/a.rb app/j.js import]
    assert_equal 0, cache['js']['manifest_dropped']
  end

  def test_js_parse_errors_fail_the_js_step_only
    js_configure(js_exe('errs.mjs', "File.write(OUT, JSON.generate('edges' => [#{js_edge.inspect}], 'errors' => [{'path' => 'x.js', 'message' => 'bad'}]))\n"))

    code, _out, err = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'failed', 'reason' => 'could not parse 1 files, first x.js: bad' }, cache['js'])
    assert_equal "js-xref: could not parse 1 files, first x.js: bad\n", err
    assert_equal ['method'], cache['edges'].map { it['kind'] }
  end

  def test_js_non_zero_exit_reports_the_last_stderr_line
    js_configure(js_exe('fail.mjs', "warn 'one'\nwarn 'js broke'\nexit 3\n"))

    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'failed', 'reason' => 'js broke (exit 3)' }, cache['js'])
  end

  def test_js_timeout_fails_the_js_step
    js_configure(js_exe('slow.mjs', "sleep 30\n"), timeout: 1)

    code, = relate

    assert_equal 0, code
    assert_equal 'timed out after 1 s', cache['js']['reason']
  end

  def test_a_missing_js_exe_fails_the_js_step
    missing = File.join(@tmp, 'nope.mjs')
    js_configure(missing)

    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'failed', 'reason' => "#{missing} does not exist" }, cache['js'])
  end

  def test_a_ruby_failure_does_not_run_js
    configure(exe: @failer, ruby: RbConfig.ruby, js_exe: js_ok, node: RbConfig.ruby)

    assert_equal 1, relate.first
    assert_equal 0, js_runs
  end

  def test_changing_js_exe_changes_the_digest_and_reruns
    js_configure(js_ok)
    relate
    first = cache['digest']
    js_configure(js_ok)
    relate

    refute_equal first, cache['digest']
    assert_equal 2, js_runs
  end

  def test_a_cache_without_js_is_not_a_hit
    js_configure(js_ok)
    relate
    path = File.join(@state.dir, 'relations.json')
    File.write(path, JSON.generate(cache.except('js')))
    relate

    assert_equal 2, js_runs
    assert cache.key?('js')
  end

  def test_a_cache_with_a_failed_js_step_is_not_a_hit
    js_configure(js_ok(errors: [{ 'path' => 'app/x.js', 'message' => 'bad' }]))
    relate
    relate

    assert_equal 2, js_runs
    assert_equal 'failed', cache['js']['source']
  end

  def gems_cmd(name, body)
    path = File.join(@tmp, name)
    File.write(path, "require 'json'\nPATHS_OUT = ARGV[ARGV.index('--paths-out') + 1]\n#{body}")
    [RbConfig.ruby, path]
  end

  def gems_ok(lines = %w[/gems/a], stdout: '{"missing":["/gems/gone"]}')
    gems_cmd('gems_ok.rb', "File.write(PATHS_OUT, #{lines.join("\n").concat("\n").inspect})\nputs 'noise'\nputs #{stdout.inspect}\n")
  end

  def argv_recorder
    exe('argv.rb', "require 'json'\nFile.write(ENV_FILE, JSON.generate('argv' => ARGV, 'gems' => (ARGV.include?('--gem-paths') ? File.read(ARGV[ARGV.index('--gem-paths') + 1]) : nil)))\nFile.write(ARGV.last, PAYLOAD_JSON)\n")
  end

  def recorded = JSON.parse(File.read(@env_file))

  def test_gems_unset_records_off_and_passes_no_gem_paths
    configure(exe: argv_recorder, ruby: RbConfig.ruby)
    relate

    assert_equal({ 'source' => 'off' }, cache['gems'])
    refute_includes recorded['argv'], '--gem-paths'
  end

  def test_gems_success_hands_the_paths_file_to_the_analyser
    configure(exe: argv_recorder, ruby: RbConfig.ruby, gems_cmd: gems_ok(%w[/gems/a /gems/b]))
    relate

    assert_equal({ 'source' => 'store', 'paths' => 2, 'missing' => ['/gems/gone'] }, cache['gems'])
    assert_includes recorded['argv'], '--gem-paths'
    assert_equal "/gems/a\n/gems/b\n", recorded['gems']
  end

  def test_gems_success_without_a_json_last_line_has_no_missing
    configure(exe: argv_recorder, ruby: RbConfig.ruby, gems_cmd: gems_ok(stdout: 'not json'))
    relate

    assert_equal({ 'source' => 'store', 'paths' => 1, 'missing' => [] }, cache['gems'])
  end

  def test_the_gems_command_gets_the_checkout_and_a_paths_out_file
    cmd = gems_cmd('gems_args.rb', "File.write(PATHS_OUT, \"/g\\n\")\nFile.write(#{File.join(@tmp, 'gems_argv.json').inspect}, JSON.generate(ARGV))\n")
    configure(exe: @ok, ruby: RbConfig.ruby, gems_cmd: cmd)
    relate

    argv = JSON.parse(File.read(File.join(@tmp, 'gems_argv.json')))
    assert_equal [@dir, '--paths-out'], argv.first(2)
  end

  def test_the_same_gem_paths_are_a_cache_hit_and_other_paths_rerun
    cmd = gems_cmd('gems_var.rb', "File.write(PATHS_OUT, File.read(#{File.join(@tmp, 'gems_content').inspect}))\n")
    File.write(File.join(@tmp, 'gems_content'), "/g/a\n")
    configure(exe: @ok, ruby: RbConfig.ruby, gems_cmd: cmd)
    relate
    relate

    assert_equal 1, runs

    File.write(File.join(@tmp, 'gems_content'), "/g/a\n/g/b\n")
    relate

    assert_equal 2, runs
    assert_equal 2, cache['gems']['paths']
  end

  def test_a_failing_gems_command_fails_the_step_only
    cmd = gems_cmd('gems_fail.rb', "warn 'no bundle'\nexit 3\n")
    configure(exe: argv_recorder, ruby: RbConfig.ruby, gems_cmd: cmd)

    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'failed', 'reason' => 'no bundle (exit 3)' }, cache['gems'])
    assert_equal 'xref', cache['source']
    refute_includes recorded['argv'], '--gem-paths'
  end

  def test_a_gems_command_that_writes_no_file_fails_the_step
    configure(exe: argv_recorder, ruby: RbConfig.ruby, gems_cmd: gems_cmd('gems_none.rb', ''))
    relate

    assert_equal 'failed', cache['gems']['source']
    refute_includes recorded['argv'], '--gem-paths'
  end

  def test_a_gems_command_timeout_fails_the_step
    configure(exe: @ok, ruby: RbConfig.ruby, timeout: 1, gems_cmd: gems_cmd('gems_slow.rb', "sleep 30\n"))
    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'failed', 'reason' => 'timed out after 1 s' }, cache['gems'])
  end

  def test_a_gems_command_that_cannot_start_fails_the_step
    configure(exe: @ok, ruby: RbConfig.ruby, gems_cmd: [File.join(@tmp, 'nope')])
    relate

    assert_match(/could not start/, cache['gems']['reason'])
  end

  def test_a_cache_with_a_failed_gems_step_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby, gems_cmd: gems_cmd('gems_fail2.rb', "exit 1\n"))
    relate
    relate

    assert_equal 2, runs
  end

  def test_a_cache_without_gems_is_not_a_hit
    configure(exe: @ok, ruby: RbConfig.ruby)
    relate
    path = File.join(@state.dir, 'relations.json')
    File.write(path, JSON.generate(cache.except('gems')))
    relate

    assert_equal 2, runs
    assert cache.key?('gems')
  end

  def gem_payload_exe(*gems)
    edges = gems.map { |gem| { 'from' => { 'path' => 'app/a.rb', 'line' => 1 }, 'to' => { 'gem' => gem, 'path' => 'lib/x.rb', 'line' => 1 }, 'via' => 'index', 'kind' => 'call' } }
    path = File.join(@tmp, "gem_payload#{rand(1_000_000)}.rb")
    File.write(path, "require 'json'\nFile.write(ARGV.last, #{JSON.generate('stats' => {}, 'edges' => edges).inspect})\nFile.write(#{@env_file.inspect}, JSON.generate('argv' => ARGV))\n")
    path
  end

  def gem_dirs(*names)
    names.map do |name|
      dir = File.join(@tmp, 'gems', name)
      FileUtils.mkdir_p(File.join(dir, 'lib'))
      File.write(File.join(dir, 'lib', 'x.rb'), "# #{name}\n")
      dir
    end
  end

  def test_gem_edges_are_requested_with_gem_paths_and_the_gem_file_is_written
    dirs = gem_dirs('solidus_core-4.8.1')
    configure(exe: gem_payload_exe('solidus_core-4.8.1'), ruby: RbConfig.ruby, gems_cmd: gems_ok(dirs))
    relate
    name = "rel-#{Digest::SHA256.hexdigest("# solidus_core-4.8.1\n")[0, 16]}.txt"

    assert_includes recorded['argv'], '--gem-edges'
    assert_equal({ 'gem:solidus_core-4.8.1/lib/x.rb' => name }, cache['outside'])
    assert_equal [name], outside_files
  end

  def test_gem_edges_are_not_requested_without_gem_paths
    configure(exe: gem_payload_exe('solidus_core-4.8.1'), ruby: RbConfig.ruby)
    relate

    refute_includes recorded['argv'], '--gem-edges'
    assert_empty cache['outside']
  end

  def test_a_private_gem_row_stays_but_its_file_is_not_written
    dirs = gem_dirs('sidekiq-pro-7.3.0', 'solidus_core-4.8.1')
    configure(exe: gem_payload_exe('sidekiq-pro-7.3.0', 'solidus_core-4.8.1'), ruby: RbConfig.ruby, gems_cmd: gems_ok(dirs))
    relate

    assert_equal ['gem:solidus_core-4.8.1/lib/x.rb'], cache['outside'].keys
    assert_equal %w[sidekiq-pro-7.3.0 solidus_core-4.8.1], cache['edges'].map { it['to']['gem'] }
  end

  def test_gems_private_is_configurable
    dirs = gem_dirs('solidus_core-4.8.1-beea540f02ba')
    configure(exe: gem_payload_exe('solidus_core-4.8.1-beea540f02ba'), ruby: RbConfig.ruby, gems_cmd: gems_ok(dirs), gems_private: %w[solidus_core])
    relate

    assert_empty cache['outside']
  end
end
