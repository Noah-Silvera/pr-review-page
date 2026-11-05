require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class LauncherTest < Minitest::Test
  LAUNCHER = File.expand_path('../../../plugins/framework-review-page/bin/review-page', __dir__)

  def launch(script, *arguments)
    Dir.mktmpdir do |dir|
      env = { 'XDG_CONFIG_HOME' => dir, 'XDG_STATE_HOME' => dir }
      out, err, status = Open3.capture3(env, RbConfig.ruby, '-W0', '-e', script, LAUNCHER, *arguments)
      [out, err, status.exitstatus]
    end
  end

  def test_an_old_ruby_is_told_what_it_needs_instead_of_crashing
    _, err, code = launch('Object.send(:remove_const, :RUBY_VERSION); RUBY_VERSION = "2.6.10"; load ARGV.shift', 'setup', 'status')

    assert_equal 1, code
    assert_equal "review-page: needs Ruby 3.4 or later, but the ruby on your PATH is 2.6.10. " \
                 "Install a newer Ruby (for example with Homebrew, asdf or rbenv), put it first on PATH, and start a new session.\n", err
  end

  def test_a_current_ruby_runs_the_cli
    out, _, code = launch('load ARGV.shift', 'setup', 'status')

    assert_equal 0, code
    assert_match(/\Asetup due: /, out)
  end
end
