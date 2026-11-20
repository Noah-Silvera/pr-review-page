require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'

module CodeLinksFixture
  Repo = Struct.new(:dir, :git_dir, :base, :head, :main, :first)

  ENVIRONMENT = { 'GIT_CONFIG_GLOBAL' => File::NULL, 'GIT_CONFIG_SYSTEM' => File::NULL }.freeze

  module_function

  def repo = @repo ||= build

  def numbered(count) = Array.new(count) { "line #{it + 1}" }.join("\n") << "\n"

  def git(dir, *args)
    out, err, status = Open3.capture3(ENVIRONMENT, 'git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t', '-c', 'commit.gpgsign=false', *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out.strip
  end

  def commit(dir, files, message)
    files.each do |name, text|
      path = File.join(dir, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, text)
    end
    git(dir, 'add', '-A')
    git(dir, 'commit', '-q', '-m', message)
    git(dir, 'rev-parse', 'HEAD')
  end

  def build
    dir = File.realpath(Dir.mktmpdir)
    Minitest.after_run { FileUtils.rm_rf(dir) }
    git(dir, 'init', '-q', '-b', 'trunk')
    base = commit(dir, base_files, 'base')
    git(dir, 'checkout', '-q', '-b', 'feature')
    first = commit(dir, head_files, 'pr')
    head = commit(dir, { 'app/models/shifted.rb' => numbered(10) }, 'pr again')
    git(dir, 'checkout', '-q', 'trunk')
    main = commit(dir, { 'app/models/main_changed.rb' => "changed on main\n" }, 'main moved on')
    Repo.new(dir, File.join(dir, '.git'), base, head, main, first)
  end

  def base_files
    {
      'package.json' => "{}\n",
      'app/package.js' => "x\n",
      'app/views/spree/admin/x/_form.html.erb' => numbered(80),
      'app/views/a/shared/_row.html.erb' => numbered(5),
      'app/views/b/shared/_row.html.erb' => numbered(5),
      'app/javascript/player_controller.js' => numbered(30),
      'app/models/order_extension.rb' => numbered(500),
      'app/models/invoice.rb' => numbered(160),
      'spec/subscribers/order_subscriber_spec.rb' => numbered(50),
      'spec/components/variants_component_spec.rb' => numbered(10),
      'lib/tasks/validate.rake' => numbered(10),
      'app/models/thing.rb' => numbered(3),
      'app/other/thing.rb' => numbered(3),
      'vendor/engine/app/models/thing.rb' => numbered(3),
      'app/a/dup_spec.rb' => numbered(3),
      'app/b/dup_spec.rb' => numbered(3),
      'app/models/main_changed.rb' => numbered(3),
      'app/models/shifted.rb' => numbered(3),
      'app/jobs/product/purge_pages_job.rb' => "module Product\n  class PurgePagesJob < ApplicationJob\n  end\nend\n",
      'app/jobs/purge_cdn_cache_job.rb' => "# frozen_string_literal: true\n\nclass PurgeCDNCacheJob\nend\n",
      'app/models/dup_thing.rb' => "class DupThing\nend\n",
      'engines/shop/app/models/dup_thing.rb' => "class DupThing\nend\n",
      'lib/foo/bar.rb' => "module Foo\n  class Bar\n  end\nend\n",
      'app/models/foo_bar.rb' => "# frozen_string_literal: true\n\nclass FooBar\nend\n",
      'app/models/no_def.rb' => "x = 1\n",
      'spec/support/stray_helper.rb' => "class StrayHelper\nend\n",
      'app/serializers/v2/refund.rb' => "module V2\n  class Refund\n  end\nend\n",
      'app/models/concerns/searchable.rb' => "module Searchable\nend\n",
      'engines/shop/app/services/shop/checkout.rb' => "module Shop\n  class Checkout\n  end\nend\n"
    }
  end

  def head_files
    {
      'app/javascript/player_controller.js' => numbered(31),
      'app/models/order_extension.rb' => numbered(501),
      'app/models/invoice.rb' => numbered(161),
      'spec/components/variants_component_spec.rb' => numbered(11),
      'app/models/thing.rb' => numbered(4),
      'app/a/dup_spec.rb' => numbered(4),
      'app/b/dup_spec.rb' => numbered(4),
      'app/models/added_by_pr.rb' => numbered(5)
    }
  end
end
