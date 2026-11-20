require_relative 'code_links_fixture'

module CodeLinksVersionsFixture
  Repo = Struct.new(:dir, :git_dir, :parent, :finding, :head, :main)

  PLAYER = ['const one = 1;', '%s', 'const three = 3;', 'const four = 4;', 'const five = 5;'].freeze

  module_function

  def repo = @repo ||= build

  def player(second) = PLAYER.map { format(it, second) }.join("\n") << "\n"

  def same(last) = "a1\na2\na3\na4\n#{last}\n"

  def build
    dir = File.realpath(Dir.mktmpdir)
    Minitest.after_run { FileUtils.rm_rf(dir) }
    CodeLinksFixture.git(dir, 'init', '-q', '-b', 'trunk')
    parent = CodeLinksFixture.commit(dir, { 'app/player.js' => player('parent_only();'), 'app/same.rb' => same('a5') }, 'parent')
    CodeLinksFixture.git(dir, 'checkout', '-q', '-b', 'feature')
    finding = CodeLinksFixture.commit(dir, { 'app/player.js' => player('changed_only();'), 'app/same.rb' => same('c5') }, 'finding')
    head_player = "// header\n// head_only marker\n#{player('changed_only();')}"
    head = CodeLinksFixture.commit(dir, { 'app/player.js' => head_player, 'app/same.rb' => same('h5') }, 'head')
    CodeLinksFixture.git(dir, 'checkout', '-q', 'trunk')
    main = CodeLinksFixture.commit(dir, { 'app/player.js' => player('changed_only();') }, 'main')
    Repo.new(dir, File.join(dir, '.git'), parent, finding, head, main)
  end
end
