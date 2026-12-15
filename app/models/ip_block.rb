# frozen_string_literal: true

# == Schema Information
#
# Table name: ip_blocks
#
#  id         :bigint(8)        not null, primary key
#  comment    :text             default(""), not null
#  expires_at :datetime
#  ip         :inet             default(#<IPAddr: IPv4:0.0.0.0/255.255.255.255>), not null
#  severity   :integer          default(0), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#
# Plain ActiveModel replacement for the retired IpBlock ActiveRecord model.
# All SQL is in IpBlockQueries.
class IpBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  CACHE_KEY = 'blocked_ips'

  EXPIRATION_DURATIONS = [1.day, 2.weeks, 1.month, 6.months, 1.year, 3.years].freeze

  SEVERITIES = {
    'sign_up_requires_approval' => 5000,
    'sign_up_block' => 5500,
    'no_access' => 9999,
  }.freeze
  SEVERITY_NAMES = SEVERITIES.invert.freeze

  INSERT_LABEL = 'IpBlockQueries::Insert'.freeze
  UPDATE_LABEL = 'IpBlockQueries::Update'.freeze
  DELETE_LABEL = 'IpBlockQueries::Delete'.freeze
  DELETE_BY_IDS_LABEL = 'IpBlockQueries::DeleteByIds'.freeze

  attribute :id, :integer, limit: 8
  attribute :comment, :string, default: ''
  attribute :expires_at, ActiveModel::Type::DateTime.new
  attribute :ip, :string
  attribute :prefix, :integer
  attribute :severity, :integer, default: 0
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :ip, :severity, presence: true
  validate :validate_ip_format
  validate :validate_severity
  validate :validate_ip_uniqueness

  class BatchEnumerator
    def initialize(collection)
      @collection = collection
    end

    def destroy_all
      records = @collection.to_a
      return 0 if records.empty?

      IpBlock.write(IpBlock::DELETE_BY_IDS_LABEL) do |db|
        IpBlockQueries::DeleteByIds.call(db, ids: records.map(&:id))
      end
      IpBlock.reset_cache!
      records.each { |record| record.send(:mark_destroyed!) }
      records.size
    end

    def each(&block)
      @collection.to_a.each(&block)
    end
  end

  class Collection
    include Enumerable

    def initialize(parts: [], binds: {}, order_part: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order_part = order_part
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      dup_collection.tap do |c|
        attrs.each do |key, value|
          case key
          when :id
            c.parts << :ids
            c.binds[:ids] = Array(value).map(&:to_i)
          when :ip
            if value.is_a?(Array)
              c.parts << :ips
              c.binds[:ips] = value.map { |address| IpBlock.network_string(address) }
            else
              c.parts << :ip
              c.binds[:ip] = IpBlock.network_string(value)
            end
          when :severity
            c.parts << :severity
            code = value.is_a?(Integer) ? value : IpBlock::SEVERITIES[value.to_s]
            c.binds[:severity] = code
          else
            raise ArgumentError, "unsupported IpBlock condition #{key.inspect}"
          end
        end
      end
    end

    def merge(other)
      raise ArgumentError, 'IpBlock merge requires an IpBlock collection' unless other.is_a?(Collection)

      dup_collection.tap do |c|
        c.parts.concat(other.parts)
        c.binds.merge!(other.binds)
        c.instance_variable_set(:@order_part, other.order_part) if other.order_part
      end
    end

    def merge!(other)
      raise ArgumentError, 'IpBlock merge requires an IpBlock collection' unless other.is_a?(Collection)

      @parts.concat(other.parts)
      @binds.merge!(other.binds)
      @order_part = other.order_part if other.order_part
      self
    end

    def containing(value)
      add_network(:containing, value)
    end

    def contained_by(value)
      add_network(:contained_by, value)
    end

    def overlapping_with(value)
      add_network(:overlapping, value)
    end

    def expired
      dup_collection.tap do |c|
        c.parts << :expired
        c.binds[:now] = Time.now.utc
      end
    end

    def order(ordering = {})
      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = case [key.to_sym, dir.to_s]
             when [:ip, 'asc'] then :order_ip_asc
             when [:ip, 'desc'] then :order_ip_desc
             when [:id, 'desc'] then :order_id_desc
             else :order_id_asc
             end
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def includes(*) = self
    def references(*) = self

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a).page(number).per(per)
    end

    def to_a_paginated_by_id(limit, options = {})
      records = to_a
      if options[:min_id].present?
        records = records.select { |r| r.id > options[:min_id].to_i }
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.sort_by(&:id).first(limit).reverse
      else
        records = records.sort_by(&:id).reverse
        records = records.select { |r| r.id < options[:max_id].to_i } if options[:max_id].present?
        records = records.select { |r| r.id > options[:since_id].to_i } if options[:since_id].present?
        records = records.first(limit)
      end
      records
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def in_batches(of: 1000)
      BatchEnumerator.new(self)
    end

    def exists? = !to_a.empty?

    def to_a
      parts = @parts.dup
      binds = @binds.dup
      if @order_part
        parts << @order_part
      end
      rows = if parts.empty?
               IpBlock.read { |db| IpBlockQueries::Collection.call(db) }
             else
               IpBlock.read { |db| IpBlockQueries::Collection.variant(*parts.uniq).call(db, **binds) }
             end
      rows.map { |row| IpBlock.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def pluck(*columns)
      to_a.map { |record| columns.one? ? record.public_send(columns.first) : columns.map { |column| record.public_send(column) } }
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    alias async_count count
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)

    protected

    attr_reader :parts, :binds, :order_part

    private

    def dup_collection
      Collection.new(parts: @parts, binds: @binds, order_part: @order_part)
    end

    def add_network(part, value)
      dup_collection.tap do |c|
        c.parts << part
        c.binds[:network] = IpBlock.network_string(value)
      end
    end
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def severities
      @severities ||= ActiveSupport::HashWithIndifferentAccess.new(SEVERITIES)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      row_hash = row.to_h
      if row_hash[:prefix]
        record = new(row_hash.except(:prefix).merge(ip: "#{row_hash[:ip]}/#{row_hash[:prefix]}"))
      else
        record = new(row_hash)
      end
      record.send(:mark_persisted!)
      record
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
      Collection.new.where(conditions)
    end

    def order(ordering = {})
      Collection.new.order(ordering)
    end

    def expired
      Collection.new.expired
    end

    def containing(value)
      Collection.new.containing(value)
    end

    def contained_by(value)
      Collection.new.contained_by(value)
    end

    def overlapping_with(value)
      Collection.new.overlapping_with(value)
    end

    SEVERITIES.each_key do |name|
      define_method("severity_#{name}") do
        Collection.new(parts: [:severity], binds: { severity: SEVERITIES[name] })
      end
    end

    def first = order(id: :asc).first

    def find(id)
      row = read { |db| IpBlockQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find IpBlock with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      where(attributes).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find IpBlock")
    end

    def count
      read { |db| IpBlockQueries::Count.call(db) }
    end

    def blocked?(remote_ip)
      blocked_ips_map.include?(remote_ip)
    end

    def reset_cache!
      Rails.cache.delete(CACHE_KEY)
    end

    def create(attributes = {})
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = {})
      record = new(attributes)
      record.save!
      record
    end

    private

    def blocked_ips_map
      Rails.cache.fetch(CACHE_KEY) do
        networks = Qsql::Rails.with_notification_name('sql.qsql.ip_blocklist') do
          HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
            IpBlockQueries::Networks.call(db, severity: SEVERITIES.fetch('no_access'))
          end
        end
        FastIpMap.new(networks.map { |network| IPAddr.new(network) })
      end
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    attrs = attributes.respond_to?(:to_h) ? attributes.to_h.symbolize_keys : (attributes || {}).symbolize_keys
    super(attrs)
  end

  def new_record? = @new_record == true
  def persisted? = !new_record? && !destroyed?
  def destroyed? = @destroyed == true

  def ==(other)
    equal?(other) || (other.instance_of?(self.class) && id.present? && id == other.id)
  end
  alias eql? ==

  def hash = id ? [self.class, id].hash : super

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    remove_instance_variable(:@expires_in) if instance_variable_defined?(:@expires_in)
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def ip
    value = self[:ip]
    return value if value.is_a?(IPAddr)
    return nil if value.blank?

    IPAddr.new(value)
  rescue IPAddr::Error
    value
  end

  def self.network_string(value)
    value.is_a?(IPAddr) ? "#{value}/#{value.prefix}" : value.to_s
  end

  def ip=(value)
    self[:ip] = self.class.network_string(value)
  end

  def to_cidr
    addr = ip
    return self[:ip].to_s unless addr.is_a?(IPAddr)

    "#{addr}/#{addr.prefix}"
  end
  alias to_log_human_identifier to_cidr

  def severity
    SEVERITY_NAMES[self[:severity]] || self[:severity]
  end

  def severity=(value)
    code = case value
           when Integer then value
           when String, Symbol then SEVERITIES[value.to_s]
           end
    self[:severity] = code
  end

  SEVERITIES.each_key do |name|
    define_method("severity_#{name}?") { self[:severity] == SEVERITIES[name] }
  end

  def expires_in
    return @expires_in if defined?(@expires_in)

    if expires_at.nil?
      nil
    else
      (expires_at - created_at).to_i
    end
  end

  def expires_in=(interval)
    self.expires_at = interval.present? ? interval.to_i.seconds.from_now : nil
    @expires_in = interval
  end

  def expired?
    expires? && expires_at < Time.now.utc
  end

  def expires?
    !expires_at.nil?
  end

  def save(validate: true)
    save!(validate:)
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!(validate: true)
    raise Mastodon::Persistence::RecordInvalid.new(self) if validate && !valid?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        IpBlockQueries::Insert.call(
          db, comment: comment.to_s, expires_at:, ip: self[:ip].to_s, severity: self[:severity] || 0,
              created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        IpBlockQueries::Update.call(
          db, id:, comment: comment.to_s, expires_at:, ip: self[:ip].to_s, severity: self[:severity] || 0,
              updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    self.class.reset_cache!
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(ActiveModel::ValidationError, self)
  end

  def expire!
    self.expires_at = Time.now.utc
    update!(expires_at: expires_at)
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| IpBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    self.class.reset_cache!
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'IpBlock was not destroyed')
  end

  def to_param
    id&.to_s
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def mark_destroyed!
    @destroyed = true
  end

  def validate_ip_format
    return if self[:ip].blank?

    IPAddr.new(self[:ip].to_s)
  rescue IPAddr::Error
    errors.add(:ip, :invalid)
  end

  def validate_severity
    errors.add(:severity, :inclusion) if severity.present? && !SEVERITY_NAMES.key?(self[:severity])
  end

  def validate_ip_uniqueness
    return unless ip.is_a?(IPAddr)

    exists = if new_record?
               self.class.read { |db| IpBlockQueries::ExistsByIp.call(db, ip: self[:ip].to_s) }
             else
               self.class.read { |db| IpBlockQueries::ExistsByIpExcept.call(db, ip: self[:ip].to_s, except_id: id.to_i) }
             end
    errors.add(:ip, :taken) if exists
  end
end
