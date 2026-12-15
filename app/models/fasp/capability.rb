# frozen_string_literal: true

# == Schema Information
#
# Table name: fasp_capabilities
#
#  id               :bigint(8)        not null, primary key
#  enabled          :boolean          default(FALSE), not null
#  name             :string           not null
#  version          :string           not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  fasp_provider_id :bigint(8)        not null
#
class Fasp::Capability
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :enabled, B, default: false
  attribute :name, S
  attribute :version, S
  attribute :created_at, T
  attribute :updated_at, T
  attribute :fasp_provider_id, I

  validates :name, presence: true
  validates :version, presence: true

  class << self
    def table_name = 'fasp_capabilities'
    def primary_key = 'id'
    def column_names = %w(id enabled name version created_at updated_at fasp_provider_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record.send(:remember_original!)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, enabled: row.enabled, name: row.name, version: row.version,
        created_at: row.created_at, updated_at: row.updated_at,
        fasp_provider_id: row.fasp_provider_id
      )
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def includes(*)
      all
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| FaspCapabilityQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Capability with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def count
      all.count
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @excluded_names = nil
      @update_attrs = nil
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :fasp_provider, :fasp_provider_id
          @filters[:fasp_provider_id] = value.respond_to?(:id) ? value.id : value
        when :name, :enabled, :version
          @filters[key] = value
        when :id
          @filters[:id] = value
        else
          raise ArgumentError, "Unsupported Fasp::Capability condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def where_not(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).symbolize_keys
      raise ArgumentError, "Unsupported Fasp::Capability negation: #{attrs.inspect}" unless attrs.keys == [:name]

      @excluded_names = Array(attrs[:name]).map(&:to_s)
      @loaded = nil
      self
    end
    alias not where_not

    def includes(*)
      self
    end

    def to_a
      return [] if @filters.key?(:id) && @filters[:id].blank?
      return [] if @filters.key?(:fasp_provider_id) && @filters[:fasp_provider_id].blank?

      @loaded ||= begin
        binds = {
          id: @filters[:id]&.to_i,
          fasp_provider_id: @filters[:fasp_provider_id]&.to_i,
          name: @filters[:name],
          enabled: @filters[:enabled],
        }
        rows = Fasp::Capability.read { |db| FaspCapabilityQueries::Rows.call(db, **binds) }
        list = rows.map { |row| Fasp::Capability.from_row(row) }
        list.reject! { |record| @excluded_names.include?(record.name) } if @excluded_names
        list
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def none? = to_a.empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def select(&block) = to_a.select(&block)
    def find_each(&block) = to_a.each(&block)
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def exists?(attributes = nil, **keywords)
      if attributes || keywords.present?
        first = where((attributes || {}).merge(keywords)).first
        !first.nil?
      else
        to_a.any?
      end
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    def find_or_create_by!(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      attrs[:fasp_provider_id] ||= @filters[:fasp_provider_id]
      find_by(attrs) || begin
        record = Fasp::Capability.new(attrs)
        record.save!
        record
      end
    end

    def create!(attributes = nil, **keywords)
      attrs = (attributes || {}).merge(keywords).to_h.symbolize_keys
      attrs[:fasp_provider_id] ||= @filters[:fasp_provider_id]
      record = Fasp::Capability.new(attrs)
      record.save!
      record
    end

    def destroy_all
      to_a.each(&:destroy)
      self
    end

    def delete_all
      if @filters.keys == [:fasp_provider_id] && @filters[:fasp_provider_id] && !@excluded_names
        Fasp::Capability.write { |db| FaspCapabilityQueries::DeleteForProvider.call(db, fasp_provider_id: @filters[:fasp_provider_id].to_i) }
      else
        to_a.each(&:destroy)
      end
      @loaded = []
      self
    end

    def update_all(attributes = {})
      attrs = attributes.to_h.symbolize_keys
      raise ArgumentError, 'only enabled updates are supported' unless attrs.keys == [:enabled]

      provider_id = @filters[:fasp_provider_id]
      raise ArgumentError, 'provider scope required' unless provider_id
      raise ArgumentError, 'unsupported capability update scope' if @excluded_names || (@filters.keys - %i(fasp_provider_id name)).any?

      Fasp::Capability.write do |db|
        FaspCapabilityQueries::UpdateEnabledWhere.call(
          db, enabled: !!attrs[:enabled], updated_at: Time.current.floor(6),
              fasp_provider_id: provider_id.to_i, name: @filters[:name]
        )
      end
      @loaded = nil
      to_a.size
    end
  end

  attr_writer :fasp_provider

  def fasp_provider
    return @fasp_provider if defined?(@fasp_provider) && @fasp_provider
    return nil if fasp_provider_id.nil?

    @fasp_provider = Fasp::Provider.find_by(id: fasp_provider_id)
  end

  def fasp_provider=(value)
    @fasp_provider = value
    self.fasp_provider_id = value&.id
  end

  def enabled? = !!enabled

  def major_version
    version.to_s.split('.').first
  end

  def save(validate: true)
    @fasp_provider.save! if @fasp_provider&.new_record?
    self.fasp_provider_id ||= @fasp_provider&.id
    return false if validate && !valid?

    @new_record ? insert_record : update_record
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    true
  end

  def destroy
    if persisted?
      self.class.write { |db| FaspCapabilityQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| FaspCapabilityQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Fasp::Capability with 'id'=#{id.inspect}" unless row

    assign_row(row)
    remember_original!
    mark_persisted
    self
  end

  private

  def remember_original!
    @original_enabled = enabled?
    @original = attribute_snapshot
  end

  def attribute_snapshot
    [enabled?, name, version, fasp_provider_id]
  end

  def assign_row(row)
    self.id = row.id
    self.enabled = row.enabled
    self.name = row.name
    self.version = row.version
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.fasp_provider_id = row.fasp_provider_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      FaspCapabilityQueries::Insert.call(
        db, enabled: enabled?, name: name, version: version,
            created_at: created_at, updated_at: updated_at,
            fasp_provider_id: fasp_provider_id
      )
    end
    assign_row(row)
    remember_original!
    mark_persisted
    self
  end

  def update_record
    return self if attribute_snapshot == @original

    was_enabled = @original_enabled
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      FaspCapabilityQueries::Update.call(
        db, id: id, enabled: enabled?, name: name, version: version,
            fasp_provider_id: fasp_provider_id, updated_at: updated_at
      )
    end
    assign_row(row) if row
    remember_original!
    update_remote_capability(was_enabled) if was_enabled != enabled?
    self
  end

  def update_remote_capability(was_enabled)
    return if was_enabled == enabled?
    return unless fasp_provider

    path = "/capabilities/#{name}/#{major_version}/activation"
    if enabled?
      Fasp::Request.new(fasp_provider).post(path)
    else
      Fasp::Request.new(fasp_provider).delete(path)
    end
  end
end
