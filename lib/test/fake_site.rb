require_relative '../site'

class FakeSite
  attr_reader :base, :page_base, :writes, :pages
  attr_accessor :before_write, :stored_settings, :settings_down

  def initialize(base = 'http://fake')
    @base = base
    @page_base = 'https://pages.fake'
    @pages = {}
    @docs = Hash.new { |h, k| h[k] = {} }
    @seq = 0
    @writes = []
    @before_write = nil
    @stored_settings = { 'repro_on_request' => true, 'repro_attempts' => 2, 'repro_eager' => false }
    @settings_version = 0
    @settings_down = false
  end

  def settings_doc
    raise GenerateReviewArtifact::Site::Unreachable, "#{@base}: connection refused" if @settings_down

    { 'settings' => @stored_settings, 'version' => @settings_version }
  end

  def settings = settings_doc.fetch('settings')

  def put_settings(settings, if_version)
    raise error('version_conflict', 'settings changed', current: @settings_version) if if_version && if_version != @settings_version

    @settings_version += 1
    @stored_settings = settings
    { 'settings' => settings, 'version' => @settings_version }
  end

  def page?(key) = @pages.key?(key)

  def put_page(key, files, replace: false)
    raise GenerateReviewArtifact::Site::Error.new('exists', 'page exists') if @pages.key?(key) && !replace
    raise error('bad_request', 'invalid file path or content') unless files.all? { |path, content| name_ok?(path, '.') && content.is_a?(String) }

    @pages[key] = files
  end

  def file(key, path) = @pages.dig(key, path)

  def docs(key, collection = nil)
    @docs[key].filter_map do |path, entry|
      c, id = path.split('/', 2)
      next if collection && c != collection

      { 'id' => id, 'data' => entry[:data], 'version' => entry[:version] }.tap { it['collection'] = c unless collection }
    end
  end

  def doc(key, collection, id)
    raise error('bad_key', 'invalid collection or id') unless name_ok?(collection) && name_ok?(id)

    entry = @docs[key]["#{collection}/#{id}"]
    entry && { 'id' => id, 'data' => entry[:data], 'version' => entry[:version] }
  end

  def version(key, path) = @docs[key][path]&.fetch(:version) || 0

  def touch(key, path, data)
    @docs[key][path] = { data:, version: version(key, path) + 1 }
  end

  def write(key, ops)
    @writes << ops
    hook, @before_write = @before_write, nil
    hook&.call
    raise error('no_page', "no page for #{key}") unless @pages.key?(key)

    staged = @docs[key].transform_values(&:dup)
    results = ops.map { apply(staged, it) }
    @docs[key] = staged
    { 'results' => results, 'seq' => @seq += 1 }
  end

  private

  def error(code, message, current: nil) = GenerateReviewArtifact::Site::Error.new(code, message, current:)

  def name_ok?(name, extra = '')
    name.is_a?(String) && !name.empty? && name.length <= 100 && name.match?(/\A[A-Za-z0-9_#{Regexp.escape(extra)}-]+\z/)
  end

  def apply(staged, op)
    raise error('bad_key', 'invalid collection or id') unless name_ok?(op['collection']) && name_ok?(op['id'])

    path = "#{op['collection']}/#{op['id']}"
    current = staged[path]&.fetch(:version) || 0
    raise error('version_conflict', "#{path} is at #{current}", current:) if op['if_version'] && op['if_version'] != current

    case op['op']
    when 'create' then raise error('exists', "#{path} exists") if staged.key?(path)
    when 'update', 'delete' then raise error('not_found', "#{path} missing") unless staged.key?(path)
    end
    data = op['op'] == 'update' ? staged[path][:data].merge(op['data']) : op['data']
    if op['op'] == 'delete'
      staged.delete(path)
    else
      staged[path] = { data:, version: current + 1 }
    end
    { 'collection' => op['collection'], 'id' => op['id'], 'version' => current + 1, 'deleted' => op['op'] == 'delete' }
  end
end
