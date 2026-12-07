require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require 'open3'
require 'rbconfig'
require_relative '../rename_migration'

class RenameMigrationTest < Minitest::Test
  Migration = GenerateReviewArtifact::RenameMigration

  def setup
    @dir = Dir.mktmpdir
    @old = File.join(@dir, 'framework-review-page')
    @new = File.join(@dir, 'pr-review-page')
    @out = StringIO.new
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def write(path, text = path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
  end

  def migrate = Migration.call(@old, @new, out: @out)

  def files(dir) = Dir.glob('**/*', File::FNM_DOTMATCH, base: dir).reject { File.directory?(File.join(dir, it)) }.sort

  def test_the_former_folder_is_renamed_when_only_it_exists
    write(File.join(@old, 'config.json'), '{"a":1}')
    write(File.join(@old, 'reviews', 'acme', 'shop', '7', 'url'), 'https://x')

    assert_equal @new, migrate
    refute File.exist?(@old)
    assert_equal '{"a":1}', File.read(File.join(@new, 'config.json'))
    assert_equal %w[config.json reviews/acme/shop/7/url], files(@new)
    assert_empty @out.string
  end

  def test_running_it_again_changes_nothing
    write(File.join(@old, 'port'), '4567')
    migrate
    before = files(@new)

    migrate

    assert_equal before, files(@new)
    refute File.exist?(@old)
  end

  def test_without_a_former_folder_nothing_is_created
    migrate

    refute File.exist?(@new)
  end

  def test_when_both_exist_the_former_files_move_in_and_the_new_ones_win
    write(File.join(@old, 'config.json'), 'old')
    write(File.join(@old, 'reviews', 'acme', 'shop', '7', 'url'), 'seven')
    write(File.join(@old, 'reviews', 'acme', 'shop', '8', 'url'), 'eight')
    write(File.join(@new, 'config.json'), 'new')
    write(File.join(@new, 'reviews', 'acme', 'shop', '8', 'url'), 'eight again')

    migrate

    assert_equal 'new', File.read(File.join(@new, 'config.json'))
    assert_equal 'seven', File.read(File.join(@new, 'reviews', 'acme', 'shop', '7', 'url'))
    assert_equal 'eight again', File.read(File.join(@new, 'reviews', 'acme', 'shop', '8', 'url'))
    assert_equal %w[config.json reviews/acme/shop/8/url], files(@old)
    assert_includes @out.string, "kept #{@old}: 2 of its files also exist in #{@new}"
  end

  def test_when_both_exist_and_nothing_clashes_the_former_folder_goes
    write(File.join(@old, 'reviews', 'acme', 'shop', '7', 'url'))
    write(File.join(@new, 'config.json'))

    migrate

    refute File.exist?(@old)
    assert_equal %w[config.json reviews/acme/shop/7/url], files(@new)
    assert_empty @out.string
  end

  def test_each_folder_follows_its_xdg_variable
    env = %w[config state cache].to_h { ["XDG_#{it.upcase}_HOME", File.join(@dir, it)] }
    %w[config state cache].each { write(File.join(@dir, it, 'framework-review-page', 'f'), it) }

    Migration.run(env:, home: File.join(@dir, 'home'), out: @out)

    assert_equal %w[config state cache], %w[config state cache].map { File.read(File.join(@dir, it, 'pr-review-page', 'f')) }
    refute %w[config state cache].any? { File.exist?(File.join(@dir, it, 'framework-review-page')) }
    refute File.exist?(File.join(@dir, 'home'))
  end

  def test_without_xdg_variables_the_folders_are_under_home
    home = File.join(@dir, 'home')
    %w[.config .local/state .cache].each { write(File.join(home, it, 'framework-review-page', 'f'), it) }

    Migration.run(env: {}, home:, out: @out)

    assert_equal %w[.config .local/state .cache], %w[.config .local/state .cache].map { File.read(File.join(home, it, 'pr-review-page', 'f')) }
  end

  def test_the_cli_moves_the_folders_before_it_runs_a_hook
    env = { 'HOME' => @dir, 'XDG_CONFIG_HOME' => File.join(@dir, 'c'), 'XDG_STATE_HOME' => File.join(@dir, 's'), 'XDG_CACHE_HOME' => File.join(@dir, 'k') }
    write(File.join(@dir, 's', 'framework-review-page', 'port'), '4567')

    Open3.capture3(env, RbConfig.ruby, File.expand_path('../main.rb', __dir__), 'hook', 'nope', stdin_data: '{}')

    assert_equal '4567', File.read(File.join(@dir, 's', 'pr-review-page', 'port'))
  end
end
