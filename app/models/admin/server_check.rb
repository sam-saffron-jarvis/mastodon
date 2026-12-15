# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_server_checks
#
#  id         :bigint(8)        not null, primary key
#  checked_at :datetime
#  data       :jsonb
#  ignored    :boolean          default(FALSE), not null
#  key        :string           not null
#  severity   :integer          default("critical"), not null
#  status     :integer          default("unprocessed"), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
class Admin::ServerCheck
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  INSERT_LABEL = 'Admin::ServerCheckQueries::Insert'.freeze
  UPDATE_LABEL = 'Admin::ServerCheckQueries::Update'.freeze
  DELETE_LABEL = 'Admin::ServerCheckQueries::Delete'.freeze
  DELETE_ALL_LABEL = 'Admin::ServerCheckQueries::DeleteAll'.freeze

  RUNNERS = [
    Admin::ServerCheck::SoftwareVersionRunner,
    Admin::ServerCheck::MediaPrivacyRunner,
    Admin::ServerCheck::DatabaseSchemaRunner,
    Admin::ServerCheck::SidekiqProcessRunner,
    Admin::ServerCheck::RulesRunner,
    Admin::ServerCheck::ElasticSearchRunner,
  ].freeze

  STATUSES = { 'unprocessed' => 0, 'running' => 1, 'ok' => 2, 'pending' => 3, 'error' => 4 }.freeze
  STATUS_NAMES = STATUSES.invert.freeze
  SEVERITIES = { 'critical' => 0, 'warning' => 1, 'suggestion' => 2 }.freeze
  SEVERITY_NAMES = SEVERITIES.invert.freeze

  attribute :id, :integer, limit: 8
  attribute :key, :string
  attribute :status, :integer, default: 0
  attribute :severity, :integer, default: 0
  attribute :ignored, :boolean, default: false
  attribute :data, :string
  attribute :checked_at, ActiveModel::Type::DateTime.new
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  delegate :async?, :sync?, :authorized?, to: :runner

  class Collection
    include Enumerable

    def initialize(conditions = {})
      @conditions = conditions.dup
    end

    def where(conditions = {})
      Collection.new(@conditions.merge(conditions.to_h.symbolize_keys))
    end

    def to_a
      keys = @conditions[:key]
      keys = Array(keys).map(&:to_s) if keys
      if keys
        rows = Admin::ServerCheck.read { |db| Admin::ServerCheckQueries::ByKeys.call(db, keys:) }
        rows.map { |row| Admin::ServerCheck.from_row(row) }
      else
        []
      end
    end
    alias to_ary to_a

    def each(&block) = to_a.each(&block)
    def empty? = to_a.empty?
    def size = to_a.size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def exists? = !to_a.empty?
    def destroy_all = to_a.each(&:destroy)
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      attrs = row.to_h.transform_keys(&:to_s)
      attrs['data'] = attrs['data'].is_a?(String) ? attrs['data'] : ActiveSupport::JSON.encode(attrs['data']) unless attrs['data'].nil?
      instantiate(attrs)
    end

    def read
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: ApplicationRecord, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
      end
    end

    def all
      Collection.new
    end
    alias unscoped all

    def where(conditions = {})
      Collection.new(conditions)
    end

    def find(id)
      row = read { |db| Admin::ServerCheckQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ServerCheck with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:key]
        row = read { |db| Admin::ServerCheckQueries::FindByKey.call(db, key: attrs[:key].to_s) }
        return row ? from_row(row) : nil
      end
      where(attrs).first
    end

    def find_or_initialize_by(attributes)
      find_by(attributes) || new(attributes)
    end

    def checks
      keys = RUNNERS.map(&:key)
      rows = read { |db| Admin::ServerCheckQueries::ByKeys.call(db, keys:) }
      records = rows.map { |row| from_row(row) }

      missing = keys - records.map(&:key)
      checks = records + missing.map { |key| new(key:) }

      checks.sort_by(&:key)
    end

    def checks_for(user)
      checks.filter_map do |check|
        next unless check.authorized?(user)

        check.tap(&:prepare)
      end
    end

    def destroy_all
      write(DELETE_ALL_LABEL) { |db| Admin::ServerCheckQueries::DeleteAll.call(db) }
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def status
    STATUS_NAMES[self[:status].to_i]
  end

  def status=(value)
    self[:status] = normalize_enum(value, STATUSES, 'status')
  end

  def severity
    SEVERITY_NAMES[self[:severity].to_i]
  end

  def severity=(value)
    self[:severity] = normalize_enum(value, SEVERITIES, 'severity')
  end

  STATUSES.each_key do |name|
    define_method(:"#{name}?") { status == name }
  end

  SEVERITIES.each_key do |name|
    define_method(:"#{name}?") { severity == name }
  end

  def ignored?
    ignored == true
  end

  def data
    raw = self[:data]
    return {} if raw.nil? || raw == ''

    raw.is_a?(String) ? ActiveSupport::JSON.decode(raw) : raw
  rescue ActiveSupport::JSON::ParseError
    {}
  end

  def data=(value)
    self[:data] = value.nil? ? nil : (value.is_a?(String) ? value : ActiveSupport::JSON.encode(value))
  end

  def key=(value)
    changed = self[:key] != value
    self[:key] = value
    @runner = nil if changed
  end

  def prepare
    run if sync?
  end

  def run
    result = runner.run

    self.status = result.status
    self.data = result.data
    self.severity = result.severity
  rescue => e
    self.status = :error
    self.data = { error: e.message }

    yield e if block_given?
  ensure
    self.checked_at = DateTime.now
  end

  def run!
    run { |e| raise e }
  end

  def running!
    self.status = :running
    save
  end

  def runner
    @runner ||= RUNNERS.find { |r| r.key == key }&.new || Admin::ServerCheck::NoopRunner.new
  end

  def reload(*)
    row = self.class.read { |db| Admin::ServerCheckQueries::Find.call(db, id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ServerCheck with 'id'=#{id.inspect}" unless row

    attrs = row.to_h.transform_keys(&:to_s)
    assign_attributes(attrs.slice(*self.class.attribute_names))
    assign_data_from_row(row.data)
    @new_record = false
    @destroyed = false
    @runner = nil
    self
  end

  def category
    return 'ignored' if ignored?
    return 'completed' if ok?
    return 'unprocessed' if unprocessed? || running?
    return 'error' if error?

    severity
  end

  # A check is important if it's not ignored, pending and of substancial severity
  def important?
    return false if ignored?
    return false unless pending?
    return false unless critical? || warning?

    true
  end

  def save
    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    now = Time.current.floor(6)
    self.created_at ||= now if new_record?
    self.updated_at ||= now if new_record?
    row = if new_record?
            self.class.write(INSERT_LABEL) do |db|
              Admin::ServerCheckQueries::Insert.call(
                db, key: key.to_s, status: self[:status].to_i, severity: self[:severity].to_i,
                    ignored: ignored?, data: self[:data], checked_at:, created_at:, updated_at:
              )
            end
          else
            self.class.write(UPDATE_LABEL) do |db|
              Admin::ServerCheckQueries::Update.call(
                db, id:, key: key.to_s, status: self[:status].to_i, severity: self[:severity].to_i,
                    ignored: ignored?, data: self[:data], checked_at:, updated_at: now
              )
            end
          end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Admin::ServerCheck with 'id'=#{id.inspect}" unless row

    assign_row(row)
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def update_attribute(name, value)
    public_send(:"#{name}=", value)
    save
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| Admin::ServerCheckQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def normalize_enum(value, mapping, name)
    return value if value.is_a?(Integer) && mapping.value?(value)
    key = value.to_s
    return mapping[key] if mapping.key?(key)

    raise ArgumentError, "'#{value}' is not a valid #{name}"
  end

  def mark_persisted!
    @new_record = false
  end

  def assign_row(row)
    attrs = row.to_h.transform_keys(&:to_s)
    attrs['data'] = raw_data_encoding(attrs['data'])
    assign_attributes(attrs.slice(*self.class.attribute_names))
    @new_record = false
    @destroyed = false
  end

  def assign_data_from_row(value)
    self[:data] = raw_data_encoding(value)
  end

  def raw_data_encoding(value)
    value.nil? || value.is_a?(String) ? value : ActiveSupport::JSON.encode(value)
  end
end
