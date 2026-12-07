require 'minitest/autorun'
require 'tmpdir'
require 'json'
require 'rbconfig'
require 'open3'
require_relative '../registry'

class RegistryTest < Minitest::Test
  Registry = GenerateReviewArtifact::Registry
  MAIN = File.expand_path('../main.rb', __dir__)

  def setup
    Registry.reset!
    @dir = Dir.mktmpdir
  end

  def teardown
    Registry.reset!
    ENV.delete('REVIEW_PAGE_EXTENSIONS')
    ENV.delete('XDG_CONFIG_HOME')
    FileUtils.rm_rf(@dir)
  end

  def extension(body)
    path = File.join(@dir, "ext#{rand(1_000_000)}.rb")
    File.write(path, body)
    path
  end

  def cli(*args, extensions: [])
    env = { 'REVIEW_PAGE_EXTENSIONS' => extensions.join(File::PATH_SEPARATOR), 'XDG_CONFIG_HOME' => @dir, 'XDG_STATE_HOME' => @dir, 'XDG_CACHE_HOME' => @dir,
            'REVIEW_SITE_URL' => 'http://127.0.0.1:9', 'REVIEW_PAGE_UNATTENDED' => nil }
    Open3.capture3(env, RbConfig.ruby, MAIN, 'setup', 'done')
    out, err, status = Open3.capture3(env, RbConfig.ruby, MAIN, *args)
    [out, err, status.exitstatus]
  end

  def test_a_registered_verb_is_listed_with_its_usage
    Registry.register_verb('hello', usage: 'hello --name N') { }

    assert_equal ['hello --name N'], Registry.usage_lines
  end

  def test_a_built_in_verb_cannot_be_replaced
    error = assert_raises(GenerateReviewArtifact::ExtensionError) { Registry.register_verb('sync', usage: 'x') { } }

    assert_match(/built-in/, error.message)
  end

  def test_a_verb_cannot_be_registered_twice
    Registry.register_verb('hello', usage: 'x') { }

    assert_raises(GenerateReviewArtifact::ExtensionError) { Registry.register_verb('hello', usage: 'y') { } }
  end

  def test_extension_paths_come_from_the_environment_before_the_config_file
    File.write(File.join(@dir, 'x'), '')
    FileUtils.mkdir_p(File.join(@dir, 'pr-review-page'))
    File.write(File.join(@dir, 'pr-review-page', 'config.json'), JSON.generate('extensions' => ['/from/config.rb']))
    ENV['XDG_CONFIG_HOME'] = @dir

    assert_equal ['/from/config.rb'], Registry.paths
    ENV['REVIEW_PAGE_EXTENSIONS'] = ['/a.rb', '/b.rb'].join(File::PATH_SEPARATOR)
    assert_equal ['/a.rb', '/b.rb'], Registry.paths
  end

  def test_a_missing_extension_is_an_error
    assert_raises(GenerateReviewArtifact::ExtensionError) { Registry.load_extensions([File.join(@dir, 'nope.rb')]) }
  end

  def test_an_extension_that_raises_is_an_error_naming_the_file
    path = extension('raise "boom"')
    error = assert_raises(GenerateReviewArtifact::ExtensionError) { Registry.load_extensions([path]) }

    assert_includes error.message, path
    assert_includes error.message, 'boom'
  end

  def test_the_cli_runs_a_verb_an_extension_registers
    path = extension(<<~RUBY)
      GenerateReviewArtifact::Registry.register_verb('hello', usage: 'hello --name N') do |arguments, site:, github_for:|
        puts "hello \#{arguments.join(',')} \#{site.class} \#{github_for.call('a/b').class}"
      end
    RUBY
    out, _, code = cli('hello', '--name', 'x', extensions: [path])

    assert_equal 0, code
    assert_equal "hello --name,x GenerateReviewArtifact::Site GenerateReviewArtifact::GitHub\n", out
  end

  def test_an_extension_verb_that_raises_refused_exits_1
    path = extension(<<~RUBY)
      GenerateReviewArtifact::Registry.register_verb('nope', usage: 'nope') { |_, **| raise GenerateReviewArtifact::Commands::Refused, 'not today' }
    RUBY
    _, err, code = cli('nope', extensions: [path])

    assert_equal 1, code
    assert_includes err, 'refused: not today'
  end

  def test_usage_lists_extension_verbs_and_an_unknown_verb_exits_2
    path = extension("GenerateReviewArtifact::Registry.register_verb('hello', usage: 'hello --name N') { }")
    _, err, code = cli('bogus', extensions: [path])

    assert_equal 2, code
    assert_includes err, 'from extensions: hello --name N'
  end

  def test_a_broken_extension_exits_2_before_any_verb_runs
    _, err, code = cli('serve', 'status', extensions: [File.join(@dir, 'nope.rb')])

    assert_equal 2, code
    assert_match(/does not exist/, err)
  end
end
