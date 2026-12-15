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

    def lookup(id)
      row = read { |db| IpBlockQueries::Find.call(db, id:) }
      from_row(row) if row
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find IpBlock with 'id'=#{id.inspect}")
    end

    def exact_block(network)
      row = read { |db| IpBlockQueries::FindByIp.call(db, ip: network_string(network)) }
      from_row(row) if row
    end

    def by_ids(ids)
      read { |db| IpBlockQueries::ByIds.call(db, ids: Array(ids).map(&:to_i)) }.map { |row| from_row(row) }
    end

    def admin_network_page(page:, overlapping: nil)
      limit = Kaminari.config.default_per_page
      offset = ([page.to_i, 1].max - 1) * limit
      binds = overlapping ? { network: network_string(overlapping) } : {}
      count_query = overlapping ? IpBlockQueries::Count.variant(:overlapping) : IpBlockQueries::Count
      page_query = overlapping ? IpBlockQueries::NetworkPage.variant(:overlapping) : IpBlockQueries::NetworkPage
      count, rows = read do |db|
        count = count_query.call(db, **binds)
        rows = offset < count ? page_query.call(db, **binds, limit:, offset:) : []
        [count, rows]
      end
      Kaminari.paginate_array(rows.map { |row| from_row(row) }, total_count: count, limit:, offset:)
    end

    def admin_cursor_page(limit, cursors)
      ascending = cursors[:min_id].present?
      before_id = cursors[:max_id].presence&.to_i
      after_id = cursors[ascending ? :min_id : :since_id].presence&.to_i
      range = StatusGraph::Record::ID_RANGE
      return [] if limit.zero? || (before_id && before_id <= range.begin) || (after_id && after_id >= range.end)

      parts = [ascending ? :ascending : :descending]
      binds = { limit: }
      if before_id && range.cover?(before_id)
        parts << :before
        binds[:before_id] = before_id
      end
      if after_id && range.cover?(after_id)
        parts << :after
        binds[:after_id] = after_id
      end
      rows = read { |db| IpBlockQueries::CursorPage.variant(*parts).call(db, **binds) }
      rows.reverse! if ascending
      rows.map { |row| from_row(row) }
    end

    def blocks_registration?(ip)
      registration_rule?(ip, 'sign_up_block')
    end

    def requires_registration_approval?(ip)
      registration_rule?(ip, 'sign_up_requires_approval')
    end

    def remove_matching_network(network, covering:)
      query = covering ? IpBlockQueries::CoveringIds : IpBlockQueries::ContainedIds
      remove_batches(query, network: network_string(network), cutoff: nil)
    end

    def remove_expired(cutoff)
      remove_batches(IpBlockQueries::ExpiredIds, cutoff:)
    end

    def each_denied_network
      networks = read { |db| IpBlockQueries::Networks.call(db, severity: SEVERITIES.fetch('no_access')) }
      networks.each { |network| yield network }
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

    def registration_rule?(ip, severity)
      read { |db| !IpBlockQueries::RegistrationPolicy.call(db, network: network_string(ip), severity: SEVERITIES.fetch(severity)).nil? }
    end

    def remove_batches(query, cutoff:, **scope)
      scope[:cutoff] = cutoff if cutoff
      after_id = nil
      total = 0
      limit = 1_000
      loop do
        ids = read do |db|
          if after_id
            query.variant(:after).call(db, **scope, limit:, after_id:)
          else
            query.call(db, **scope, limit:)
          end
        end
        break if ids.empty?

        total += write(DELETE_BY_IDS_LABEL) { |db| IpBlockQueries::DeleteByIds.call(db, ids:, cutoff:) }
        reset_cache!
        break if ids.size < limit

        after_id = ids.last
      end
      total
    end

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
