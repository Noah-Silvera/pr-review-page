require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'fileutils'
require 'rbconfig'
require 'open3'
require_relative '../repro_command'
require_relative 'fake_site'

module ReproFixture
  ENV_KEYS = %w[XDG_STATE_HOME XDG_CONFIG_HOME GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM JJ_CONFIG JJ_USER JJ_EMAIL GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL].freeze
  KEY = 'acme/shop/7'.freeze

  FAKE_TEST = <<~'RUBY'.freeze
    require 'json'
    spec_path, json_out = ARGV
    lines = File.read(spec_path).lines.map(&:strip).reject(&:empty?)
    examples = lines.map do |line|
      kind, rest = line.split(' ', 2)
      klass = 'RSpec::Expectations::ExpectationNotMetError'
      ok = case kind
           when 'want' then (file, value = rest.split('=')) && File.exist?(file) && File.read(file).strip == value
           when 'absent' then !File.exist?(rest)
           when 'boom' then klass = 'RuntimeError'; false
           when 'write' then File.write(rest, 'x'); true
           when 'sleep' then sleep rest.to_f; true
           else false
           end
      { 'full_description' => line, 'status' => ok ? 'passed' : 'failed', 'exception' => ok ? nil : { 'class' => klass, 'message' => "expected #{line}" } }
    end
    summary = { 'example_count' => examples.size, 'errors_outside_of_examples_count' => 0, 'duration' => 0.1 }
    File.write(json_out, JSON.generate('examples' => examples, 'summary' => summary, 'summary_line' => "#{examples.size} examples")) if json_out
    puts examples.map { "#{it['status']}: #{it['full_description']}" }
    exit(examples.all? { it['status'] == 'passed' } ? 0 : 1)
  RUBY

  def setup_repro
    @tmp = File.realpath(Dir.mktmpdir)
    @saved = ENV.to_h.slice(*ENV_KEYS)
    File.write(File.join(@tmp, 'jj.toml'), '')
    ENV['XDG_STATE_HOME'] = File.join(@tmp, 'state')
    ENV['XDG_CONFIG_HOME'] = File.join(@tmp, 'config')
    ENV['GIT_CONFIG_GLOBAL'] = File::NULL
    ENV['GIT_CONFIG_SYSTEM'] = File::NULL
    ENV['JJ_CONFIG'] = File.join(@tmp, 'jj.toml')
    ENV['JJ_USER'] = 'Tester'
    ENV['JJ_EMAIL'] = 'tester@example.com'
    %w[GIT_AUTHOR_NAME GIT_COMMITTER_NAME].each { ENV[it] = 'Tester' }
    %w[GIT_AUTHOR_EMAIL GIT_COMMITTER_EMAIL].each { ENV[it] = 'tester@example.com' }
    @state = GenerateReviewArtifact::State.new(KEY)
  end

  def teardown_repro
    FileUtils.rm_rf(@tmp)
    ENV_KEYS.each { ENV.delete(it) }
    @saved.each { |k, v| ENV[k] = v }
  end

  def sh(*argv, chdir: nil)
    out, err, status = Open3.capture3(*argv, **(chdir ? { chdir: } : {}))
    raise "#{argv.join(' ')} failed: #{err}" unless status.success?

    out
  end

  def put(root, files)
    files.each do |name, text|
      path = File.join(root, name)
      FileUtils.mkdir_p(File.dirname(path))
      text.nil? ? FileUtils.rm_f(path) : File.write(path, text)
    end
  end

  def make_git_repo(origin: 'https://github.com/acme/shop.git')
    root = File.join(@tmp, 'repo')
    sh('git', 'init', '-q', '-b', 'main', root)
    sh('git', '-C', root, 'remote', 'add', 'origin', origin) if origin
    commit = lambda do |files, message|
      put(root, files)
      sh('git', '-C', root, 'add', '-A')
      sh('git', '-C', root, 'commit', '-q', '-m', message)
      sh('git', '-C', root, 'rev-parse', 'HEAD').strip
    end
    @shas = [commit.call({ 'fake_test.rb' => FAKE_TEST, 'lib.txt' => "v1\n", 'legacy.txt' => "old\n" }, 'c1'),
             commit.call({ 'lib.txt' => "v2\n" }, 'c2'),
             commit.call({ 'other.txt' => "o\n" }, 'c3')]
    root
  end

  def make_jj_repo
    root = File.join(@tmp, 'jjrepo')
    sh('jj', 'git', 'init', '--no-colocate', root)
    commit = lambda do |files, message|
      put(root, files)
      sh('jj', '-R', root, 'commit', '-m', message)
      sh('jj', '-R', root, 'log', '--no-graph', '-r', '@-', '-T', 'commit_id').strip
    end
    @shas = [commit.call({ 'fake_test.rb' => FAKE_TEST, 'lib.txt' => "v1\n", 'legacy.txt' => "old\n" }, 'c1'),
             commit.call({ 'lib.txt' => "v2\n" }, 'c2'),
             commit.call({ 'other.txt' => "o\n" }, 'c3')]
    root
  end

  def link_review(root)
    FileUtils.mkdir_p(File.join(@state.dir, 'build'))
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => root))
    data = { 'pr' => { 'head_sha' => @shas[2], 'merge_base' => @shas[0] }, 'commits' => [{ 'sha' => @shas[1] }, { 'sha' => @shas[2] }] }
    File.write(File.join(@state.dir, 'build', 'review-data.json'), JSON.generate(data))
  end

  def repo_config(repro)
    file = File.join(ENV['XDG_CONFIG_HOME'], 'framework-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'repro' => repro } }))
  end

  def auto_config(**extra)
    repo_config({ 'runner' => 'auto', 'classifier' => 'rspec', 'test_command' => [RbConfig.ruby, 'fake_test.rb', '{spec_path}', '{json_out}'],
                  'display_command' => 'bin/test {spec_path}' }.merge(extra.transform_keys(&:to_s)))
  end

  def spec_file(text, name = 'spec.txt')
    path = File.join(@tmp, name)
    File.write(path, text)
    path
  end

  def patch_file(name, text)
    path = File.join(@tmp, name)
    File.write(path, text)
    path
  end

  def rcommand(*args) = capture_io { @exit = GenerateReviewArtifact::ReproCommand.run(args, site: @site || FakeSite.new) }.first

  def new_repro(id = 'alpha', spec: "want lib.txt=v1\n", spec_path: 'spec/alpha_spec.rb', extra: [])
    rcommand('new', KEY, id, '--spec-path', spec_path, '--spec-file', spec_file(spec), *extra)
  end

  def record(id = 'alpha') = JSON.parse(File.read(File.join(@state.dir, 'repro', "#{id}.json")))

  def removal_patch(path, from, to)
    <<~PATCH
      diff --git a/#{path} b/#{path}
      --- a/#{path}
      +++ b/#{path}
      @@ -1 +1 @@
      -#{from}
      +#{to}
    PATCH
  end
end
