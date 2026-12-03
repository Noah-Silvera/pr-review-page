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
    @spec_file = File.join(@tmp, 'feed_spec.json')
    @script = File.join(@tmp, 'feed.rb')
    File.write(@script, <<~RUBY)
      require 'json'
      spec = JSON.parse(File.read(#{@spec_file.inspect}))
      if ARGV.last == '--identity'
        if spec['identity_error']
          warn spec['identity_error']
          exit 3
        end
        puts spec['identity']
        exit 0
      end
      File.write(#{@runs.inspect}, 'x', mode: 'a')
      list = ARGV.index('--changed') && File.read(ARGV[ARGV.index('--changed') + 1])
      File.write(#{@env_file.inspect}, JSON.generate('env' => ENV.to_h, 'argv' => ARGV, 'changed' => list))
      sleep spec['sleep'] if spec['sleep']
      Array(spec['stderr']).each { warn it }
      exit spec['exit'] if spec['exit']
      File.write(ARGV.last, spec['raw'] || JSON.generate(spec['output']))
    RUBY
    @cmd = [RbConfig.ruby, @script]
    feed
    write_record
  end

  def teardown = teardown_repro

  def feed(**spec)
    spec = { 'identity' => 'id1', 'output' => PAYLOAD }.merge(spec.transform_keys(&:to_s))
    spec['output'] = lsp_output(spec['output']) if spec['output'].is_a?(Hash) && spec['output']['edges'].is_a?(Array)
    File.write(@spec_file, JSON.generate(spec))
  end

  def lsp_output(output)
    dirs = Array(output.dig('gems', 'dirs'))
    output.merge('edges' => output['edges'].map { lsp_row(it, dirs) })
  end

  def lsp_row(edge, gem_dirs)
    from = edge['from']
    to = edge['to']
    target_dir = to['gem'] ? gem_dirs.find { File.basename(it) == to['gem'] } || File.join('/nowhere', to['gem']) : @dir
    start = { 'line' => from['line'] - 1, 'character' => from['col'].to_i }
    target = { 'start' => { 'line' => to['line'] - 1, 'character' => 0 }, 'end' => { 'line' => to['line'] - 1, 'character' => 0 } }
    row = { 'uri' => "file://#{File.join(@dir, from['path'])}", 'originSelectionRange' => { 'start' => start, 'end' => start.merge('character' => from['end_col'].to_i) },
            'targetUri' => "file://#{File.join(target_dir, to['path'])}", 'targetRange' => target, 'targetSelectionRange' => target, 'rule' => edge['kind'] }
    row['basis'] = edge['via'] if edge['via']
    row.merge(edge.except('from', 'to', 'kind', 'via'))
  end

  def feed_output(**parts) = feed(output: PAYLOAD.merge(parts.transform_keys(&:to_s)))

  def edge(from, to, kind: 'call', **extra) = { 'from' => { 'path' => from, 'line' => 1 }, 'to' => { 'path' => to, 'line' => 1 }, 'via' => 'index', 'kind' => kind }.merge(extra.transform_keys(&:to_s))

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

  def configure(**relations)
    relations = { cmd: @cmd }.merge(relations)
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

  def recorded = JSON.parse(File.read(@env_file))

  def folded_pairs = cache['edges'].map { [it['from']['path'], it['to']['path'], it['kind']] }

  def outside_files = Dir.children(File.join(@state.dir, 'related-files')).sort

  def test_refuses_without_a_cmd
    File.delete(File.join(ENV['XDG_CONFIG_HOME'], 'framework-review-page', 'config.json')) if File.exist?(File.join(ENV['XDG_CONFIG_HOME'], 'framework-review-page', 'config.json'))

    error = assert_raises(Refused) { relate }

    assert_equal 'relations.cmd is not set: point it at a relations feed command (config set --repo relations.cmd ...)', error.message
  end

  def test_refuses_without_a_checkout
    configure
    FileUtils.rm_f(File.join(@state.dir, 'checkout.json'))

    assert_match(/run checkout up first/, assert_raises(Refused) { relate }.message)
  end

  def test_refuses_when_the_checkout_directory_is_gone
    configure
    write_record(dir: File.join(@tmp, 'gone'))

    assert_match(/run checkout up first/, assert_raises(Refused) { relate }.message)
  end

  def test_refuses_on_a_head_mismatch
    configure
    other = 'o' * 40

    error = assert_raises(Refused) { relate(sha: other) }

    assert_includes error.message, @head
    assert_includes error.message, other
  end

  def test_success_writes_the_folded_cache
    configure

    code, out, = relate
    data = cache

    assert_equal 0, code
    assert_equal "#{File.join(@state.dir, 'relations.json')}\n", out
    assert_equal [4, 'xref', @head, 'mb1', 2, %w[rails], { 'strange' => 1 }], data.values_at('version', 'source', 'head_sha', 'merge_base', 'walk_errors', 'plugins', 'unmapped')
    assert_match(/\A[0-9a-f]{64}\z/, data['digest'])
    assert_match(/\A\d{4}-\d\d-\d\dT.*Z\z/, data['built_at'])
    assert_equal [{ 'from' => { 'path' => 'app/a.rb', 'line' => 1 }, 'to' => { 'path' => 'app/b.rb', 'line' => 4 }, 'kind' => 'method', 'why' => 'first line', 'sure' => true, 'count' => 2 }], data['edges']
    assert_equal({ 'source' => 'off' }, data['js'])
    assert_equal({ 'source' => 'off' }, data['gems'])
    assert_equal [], Dir.glob("#{@state.dir}/relations.json.*")
  end

  def test_the_feed_is_run_with_the_checkout_the_changed_files_and_an_out_file
    configure
    relate

    argv = recorded['argv']
    assert_equal [@dir, '--changed'], argv.first(2)
    assert_equal '--out', argv[3]
    assert_equal 5, argv.size
    assert_equal "app/a.rb\n", recorded['changed']
  end

  def test_the_cmd_may_carry_its_own_arguments
    configure(cmd: [*@cmd, '--rules', 'x.yml'])
    relate

    assert_equal ['--rules', 'x.yml', @dir, '--changed'], recorded['argv'].first(4)
  end

  def test_a_second_run_is_a_cache_hit
    configure
    relate

    code, out, = relate

    assert_equal 0, code
    assert_equal "#{File.join(@state.dir, 'relations.json')}\n", out
    assert_equal 1, runs
  end

  def test_a_changed_identity_reruns_and_the_same_identity_hits
    configure
    relate
    digest = cache['digest']
    feed(identity: 'id2')
    relate

    assert_equal 2, runs
    refute_equal digest, cache['digest']

    relate

    assert_equal 2, runs
  end

  def test_the_identity_is_the_stripped_stdout
    feed(identity: "  id1  \n")
    configure
    relate
    digest = cache['digest']
    feed(identity: 'id1')
    relate

    assert_equal digest, cache['digest']
    assert_equal 1, runs
  end

  def test_changing_the_cmd_timeout_or_gems_private_reruns
    configure
    relate
    configure(timeout: 90)
    relate
    configure(timeout: 90, gems_private: %w[x])
    relate
    configure(cmd: [*@cmd, '--flag'], timeout: 90, gems_private: %w[x])
    relate

    assert_equal 4, runs
  end

  def test_a_version_3_cache_with_a_matching_key_is_not_a_hit
    configure
    relate
    File.write(File.join(@state.dir, 'relations.json'), JSON.generate(cache.merge('version' => 3)))
    relate

    assert_equal 2, runs
    assert_equal 4, cache['version']
  end

  def test_force_runs_again
    configure
    relate
    relate('--force')

    assert_equal 2, runs
  end

  def test_the_child_environment_is_scrubbed
    configure
    saved = ENV.to_h.slice('RUBYOPT', 'RUBYLIB', 'GEM_HOME', 'GEM_PATH')
    ENV['RUBYOPT'] = '-W0'
    ENV['RUBYLIB'] = '/nowhere'
    ENV['GEM_HOME'] = '/nowhere'
    ENV['GEM_PATH'] = '/nowhere'
    relate
    child = recorded['env']

    %w[RUBYOPT RUBYLIB GEM_HOME GEM_PATH].each { refute child.key?(it), it }
    assert_equal ENV['PATH'], child['PATH']
  ensure
    %w[RUBYOPT RUBYLIB GEM_HOME GEM_PATH].each { ENV.delete(it) }
    saved.each { |key, value| ENV[key] = value }
  end

  def test_a_timeout_writes_a_failed_record
    feed(sleep: 30)
    configure(timeout: 1)

    code, _out, err = relate
    data = cache

    assert_equal 1, code
    assert_equal "timed out after 1 s\n", err
    assert_equal ['failed', 'timed out after 1 s', @head, 'mb1'], data.values_at('source', 'reason', 'head_sha', 'merge_base')
    assert_nil data['edges']
  end

  def test_a_non_zero_exit_writes_the_last_stderr_line_and_status
    feed(stderr: ['first', 'boom happened', ''], exit: 2)
    configure

    code, _out, err = relate

    assert_equal 1, code
    assert_equal "boom happened (exit 2)\n", err
    assert_equal 'failed', cache['source']
    assert_equal 4, cache['version']
  end

  def test_a_long_stderr_line_is_cut_at_200
    feed(stderr: ['x' * 300], exit: 1)
    configure
    relate

    assert_equal "#{'x' * 200} (exit 1)", cache['reason']
  end

  def test_no_stderr_gives_the_bare_exit
    feed(exit: 4)
    configure
    relate

    assert_equal 'exited 4', cache['reason']
  end

  def test_unparseable_output_is_a_failure_and_a_failure_is_not_cached
    feed(raw: 'not json')
    configure

    assert_equal 1, relate.first
    assert_equal 'output was not valid JSON', cache['reason']
    feed

    assert_equal 0, relate.first
    assert_equal 'xref', cache['source']
  end

  def test_output_without_an_edges_array_is_a_failure
    feed(output: { 'edges' => 'no' })
    configure

    assert_equal 1, relate.first
    assert_equal 'output was not the expected JSON', cache['reason']
  end

  def test_a_missing_cmd_executable_is_an_identity_failure
    configure(cmd: [File.join(@tmp, 'nope')])

    code, = relate

    assert_equal 1, code
    assert_match(/could not start/, cache['reason'])
    assert_equal ['failed', @head, 'mb1'], cache.values_at('source', 'head_sha', 'merge_base')
    assert_equal 0, runs
  end

  def test_an_identity_failure_is_a_run_failure
    feed(identity_error: 'no identity here')
    configure

    code, _out, err = relate

    assert_equal 1, code
    assert_equal "no identity here (exit 3)\n", err
    assert_equal ['failed', 'no identity here (exit 3)', @head, 'mb1'], cache.values_at('source', 'reason', 'head_sha', 'merge_base')
    assert_equal 0, runs
  end

  def test_an_identity_timeout_is_a_run_failure
    File.write(@script, "sleep 30\n")
    configure(timeout: 1)

    assert_equal 1, relate.first
    assert_equal 'timed out after 1 s', cache['reason']
  end

  def payload_feed(targets)
    edges = targets.flat_map do |file, kinds|
      kinds.map { |kind| edge('app/a.rb', file, kind:) }
    end
    feed(output: { 'stats' => {}, 'edges' => edges })
  end

  def test_files_outside_the_pr_are_written_and_named_by_content
    File.write(File.join(@dir, 'app', 'b.rb'), "class B\nend\n")
    configure
    relate
    name = "rel-#{Digest::SHA256.hexdigest("class B\nend\n")[0, 16]}.txt"

    assert_equal({ 'app/b.rb' => name }, cache['outside'])
    assert_equal [name], outside_files
    assert_equal "class B\nend\n", File.read(File.join(@state.dir, 'related-files', name))
  end

  def test_changed_and_unreadable_files_are_not_outside_files
    configure
    relate

    assert_equal({}, cache['outside'])
    assert_equal [], outside_files
  end

  def test_a_file_over_the_per_file_cap_is_skipped
    File.write(File.join(@dir, 'app', 'big.rb'), 'x' * 400_001)
    File.write(File.join(@dir, 'app', 'ok.rb'), 'x' * 400_000)
    payload_feed([['app/big.rb', %w[call]], ['app/ok.rb', %w[call]]])
    configure
    relate

    assert_equal ['app/ok.rb'], cache['outside'].keys
  end

  def test_the_total_cap_stops_at_the_most_referenced_files_first
    names = (1..31).map { format('app/f%02d.rb', it) }
    names.each_with_index { |file, i| File.write(File.join(@dir, file), "#{'x' * 398_990}#{format('%010d', i)}") }
    payload_feed(names.each_with_index.map { |file, i| [file, i == 30 ? %w[call ruby.const] : %w[call]] })
    configure
    relate
    kept = cache['outside'].keys

    assert_equal 30, kept.size
    assert_includes kept, 'app/f31.rb'
    assert_equal 'app/f31.rb', kept.first
    refute_includes kept, 'app/f30.rb'
  end

  def test_a_cache_without_outside_is_not_a_hit
    configure
    relate
    File.write(File.join(@state.dir, 'relations.json'), JSON.generate(cache.except('outside')))
    relate

    assert_equal 2, runs
    assert cache.key?('outside')
  end

  def test_a_rerun_replaces_the_related_files
    File.write(File.join(@dir, 'app', 'b.rb'), 'one')
    configure
    relate
    first = outside_files
    File.write(File.join(@dir, 'app', 'b.rb'), 'two')
    relate('--force')

    refute_equal first, outside_files
    assert_equal 1, outside_files.size
    assert_equal [], Dir.glob("#{@state.dir}/related-files-*")
  end

  def js_edge = edge('app/a.rb', 'app/j.js', kind: 'js.import')

  def manifest_edge(line) = edge('app/a.rb', 'package.json', kind: 'js.import').merge('to' => { 'path' => 'package.json', 'line' => line })

  def js_feed(*edges, js: nil)
    feed(output: { 'stats' => {}, 'edges' => edges, 'js' => js || { 'source' => 'js-xref', 'edges' => edges.size } })
  end

  def test_js_edges_are_folded_and_the_js_hash_is_kept
    js_feed(js_edge)
    configure

    code, = relate

    assert_equal 0, code
    assert_equal({ 'source' => 'js-xref', 'edges' => 1, 'manifest_dropped' => 0 }, cache['js'])
    assert_includes folded_pairs, %w[app/a.rb app/j.js import]
  end

  def test_added_lines_reads_the_new_side_of_each_hunk
    patch = "@@ -1,3 +1,4 @@\n a\n-b\n+c\n+d\n e\n\\ No newline at end of file\n@@ -10,2 +11,3 @@ ctx\n x\n+y\n z\n"

    assert_equal Set[2, 3, 12], Relations.added_lines(patch)
    assert_equal Set.new, Relations.added_lines(nil)
  end

  def test_a_manifest_import_is_kept_only_on_an_added_line
    js_feed(manifest_edge(26), manifest_edge(28))
    configure
    files = [{ 'filename' => 'app/a.rb' }, { 'filename' => 'package.json', 'patch' => "@@ -25,2 +25,3 @@\n a\n+b\n c\n" }]

    relate(files:)

    assert_includes folded_pairs, %w[app/a.rb package.json import]
    assert_equal 1, cache['edges'].count { it['to']['path'] == 'package.json' }
    assert_equal 1, cache['js']['manifest_dropped']
    assert_equal 2, cache['js']['edges']
  end

  def test_a_manifest_import_is_dropped_when_package_json_is_not_in_the_pr
    js_feed(manifest_edge(26))
    configure

    relate

    refute_includes folded_pairs.map { it[1] }, 'package.json'
    assert_equal 1, cache['js']['manifest_dropped']
  end

  def test_an_import_of_another_file_is_not_dropped
    js_feed(js_edge)
    configure

    relate

    assert_includes folded_pairs, %w[app/a.rb app/j.js import]
    assert_equal 0, cache['js']['manifest_dropped']
  end

  def test_manifest_dropped_is_not_counted_unless_js_xref_ran
    js_feed(manifest_edge(26), js: { 'source' => 'off' })
    configure
    relate

    assert_equal({ 'source' => 'off' }, cache['js'])
  end

  def test_a_failed_js_step_warns_and_still_succeeds
    js_feed(js: { 'source' => 'failed', 'reason' => 'could not parse 1 files' })
    configure

    code, _out, err = relate

    assert_equal 0, code
    assert_equal "js-xref: could not parse 1 files\n", err
    assert_equal 'failed', cache['js']['source']
  end

  def test_a_cache_with_a_failed_js_step_is_not_a_hit
    js_feed(js: { 'source' => 'failed', 'reason' => 'x' })
    configure
    relate
    relate

    assert_equal 2, runs
  end

  def test_a_cache_without_js_is_not_a_hit
    configure
    relate
    File.write(File.join(@state.dir, 'relations.json'), JSON.generate(cache.except('js')))
    relate

    assert_equal 2, runs
    assert cache.key?('js')
  end

  def test_a_cache_with_a_failed_gems_step_is_not_a_hit
    feed_output(gems: { 'source' => 'failed', 'reason' => 'x' })
    configure
    relate
    relate

    assert_equal 2, runs
  end

  def test_a_cache_without_gems_is_not_a_hit
    configure
    relate
    File.write(File.join(@state.dir, 'relations.json'), JSON.generate(cache.except('gems')))
    relate

    assert_equal 2, runs
    assert cache.key?('gems')
  end

  def test_the_gems_hash_is_kept_without_its_dirs
    gems = { 'source' => 'store', 'paths' => 1, 'missing' => ['/gems/gone'], 'dirs' => ['/gems/a'] }
    feed_output(gems:)
    configure
    relate

    assert_equal gems.except('dirs'), cache['gems']
  end

  def gem_edge(gem) = { 'from' => { 'path' => 'app/a.rb', 'line' => 1 }, 'to' => { 'gem' => gem, 'path' => 'lib/x.rb', 'line' => 1 }, 'via' => 'index', 'kind' => 'call' }

  def gem_dirs(*names)
    names.map do |name|
      dir = File.join(@tmp, 'gems', name)
      FileUtils.mkdir_p(File.join(dir, 'lib'))
      File.write(File.join(dir, 'lib', 'x.rb'), "# #{name}\n")
      dir
    end
  end

  def gem_feed(names, dirs)
    feed(output: { 'stats' => {}, 'edges' => names.map { gem_edge(it) }, 'gems' => { 'source' => 'store', 'paths' => dirs.size, 'missing' => [], 'dirs' => dirs } })
  end

  def test_the_gem_file_is_read_from_gems_dirs
    dirs = gem_dirs('solidus_core-4.8.1')
    gem_feed(%w[solidus_core-4.8.1], dirs)
    configure
    relate
    name = "rel-#{Digest::SHA256.hexdigest("# solidus_core-4.8.1\n")[0, 16]}.txt"

    assert_equal({ 'gem:solidus_core-4.8.1/lib/x.rb' => name }, cache['outside'])
    assert_equal [name], outside_files
  end

  def test_a_target_outside_the_checkout_and_gems_dirs_is_dropped_and_counted
    gem_feed(%w[solidus_core-4.8.1], gem_dirs('other-1.0'))
    configure
    relate

    assert_empty cache['outside']
    assert_empty cache['edges']
    assert_equal 1, cache['dropped']
  end

  def test_gem_edges_without_gems_dirs_write_no_file
    feed(output: { 'stats' => {}, 'edges' => [gem_edge('solidus_core-4.8.1')] })
    configure
    relate

    assert_empty cache['outside']
    assert_equal 1, cache['dropped']
  end

  def test_lsp_rows_become_the_pages_edges
    configure
    relate

    assert_equal 0, cache['dropped']
    assert_equal({ 'strange' => 1 }, cache['unmapped'])
    assert_equal [%w[app/a.rb app/b.rb]], cache['edges'].map { [it['from']['path'], it['to']['path']] }.uniq.sort
  end

  def test_a_private_gem_row_stays_but_its_file_is_not_written
    gem_feed(%w[sidekiq-pro-7.3.0 solidus_core-4.8.1], gem_dirs('sidekiq-pro-7.3.0', 'solidus_core-4.8.1'))
    configure
    relate

    assert_equal ['gem:solidus_core-4.8.1/lib/x.rb'], cache['outside'].keys
    assert_equal %w[sidekiq-pro-7.3.0 solidus_core-4.8.1], cache['edges'].map { it['to']['gem'] }
  end

  def test_gems_private_is_configurable
    gem_feed(%w[solidus_core-4.8.1-beea540f02ba], gem_dirs('solidus_core-4.8.1-beea540f02ba'))
    configure(gems_private: %w[solidus_core])
    relate

    assert_empty cache['outside']
  end

  def test_source_on_feed_edges_is_carried_onto_folded_rows
    feed(output: { 'stats' => {}, 'edges' => [edge('app/a.rb', 'app/b.rb', source: 'interim'), edge('app/a.rb', 'app/b.rb', source: 'official'), edge('app/a.rb', 'app/c.rb', source: 'interim')] })
    configure
    relate

    assert_equal({ 'app/b.rb' => 'official', 'app/c.rb' => 'interim' }, cache['edges'].to_h { [it['to']['path'], it['source']] })
  end

  def test_the_official_gap_notes_are_kept_in_the_cache
    note = { 'id' => 'erb-route-helpers', 'groups' => ['Routes to'], 'ext' => ['.erb'], 'text' => 'Route helpers called from ERB get no answer.', 'fix' => nil, 'state' => 'none found' }
    feed(output: { 'stats' => {}, 'edges' => [edge('app/a.rb', 'app/b.rb', source: 'official')], 'official' => { 'gaps' => [note] } })
    configure
    relate

    assert_equal [note], cache['gaps']
  end

  def test_a_feed_without_the_official_leg_keeps_no_gap_notes
    configure
    relate

    assert_equal [], cache['gaps']
  end

  def test_rows_have_no_source_when_no_edge_has_one
    configure
    relate

    refute cache['edges'].first.key?('source')
  end
end
