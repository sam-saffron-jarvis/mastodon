# frozen_string_literal: true

class AccountReachFilter
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  TARGET_FALSE_POSITIVE_RATE = 0.0001
  TARGET_SATURATION_FALSE_POSITIVE_RATE = 0.75
  BLOOM_FILTER_TARGET_CAPACITIES = [50, 100, 350, 1_000, 1_500, 5_000].freeze
  BATCH_SIZE = 500
  DEBOUNCE_DELAY = 5.minutes

  COLUMN_NAMES = %w(id account_id bloom_filter salt saturated created_at updated_at).freeze

  class ByteaType < ActiveModel::Type::Value
    def cast(value)
      return nil if value.nil?
      return value unless value.is_a?(String)

      if value.start_with?("\\x")
        [value[2..]].pack('H*')
      else
        value
      end
    end
  end

  class BloomFilterSerializer
    def self.load(value)
      return [] if value.nil?

      value = MessagePack.unpack(value)
      value = [value] unless value.first.is_a?(Array)

      value.map do |marshal|
        BloomFit.allocate.tap { |bf| bf.marshal_load(marshal) }
      end
    end

    def self.dump(value)
      return nil if value.empty?

      MessagePack.pack(value.map(&:marshal_dump))
    end
  end

  class Collection
    def initialize(account_id)
      @account_id = account_id
    end

    def delete_all
      AccountReachFilter.remove_for_account(@account_id)
    end
  end

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :bloom_filter, ByteaType.new
  attribute :salt, :string
  attribute :saturated, :boolean, default: false
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  class << self
    include Redisable
    include Lockable
    include AuthorizedFetchHelper

    def table_name = 'account_reach_filters'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountReachFilter')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def primary_key = 'id'

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def for_account(account_id)
      return if account_id.nil?

      row = read { |db| AccountReachFilterQueries::FindByAccountId.call(db, account_id:) }
      instantiate(row.attributes) if row
    end

    def remove_for_account(account_id)
      write { |db| AccountReachFilterQueries::DeleteByAccountId.call(db, account_id:) }
    end

    def provision_for_signed_fetch!(account_id)
      return unless actors_require_signature?

      new(account_id:).save!
    end

    def install_staged_for_account!(filter, account_id)
      filter.account_id = account_id
      current = for_account(account_id)
      unless current
        filter.save!
        return filter
      end

      # Building a blank filter on an account that already tracks reach must
      # not erase known inboxes. An explicitly populated replacement is
      # installed with the same lock that protects queued additions.
      return current if !filter.saturated? && filter.bloom_filters.empty?

      with_consolidation_lock(current.id) do
        current.reload
        current.salt = filter.salt
        current.bloom_filters = filter.bloom_filters
        current.saturated = filter.saturated?
        current.save!
      end
      current
    end

    def record_reach_for(account_id, inbox_url)
      return remove_for_account(account_id) unless actors_require_signature?
      return if inbox_url.blank?

      # This is the hot per-fetch path; do not load the Bloom filter itself.
      filter_id = read { |db| AccountReachFilterQueries::UnsaturatedIdForAccount.call(db, account_id:) }
      return unless filter_id

      host = Addressable::URI.parse(inbox_url).normalized_host
      with_redis { |redis| redis.sadd(queue_key(filter_id), host) }
      UpdateAccountReachWorker.perform_in(DEBOUNCE_DELAY, filter_id)
    end

    def consolidate_pending!(filter_id)
      id = Account.cast_id(filter_id)
      return unless id

      with_consolidation_lock(id) do
        row = read { |db| AccountReachFilterQueries::Find.call(db, id:) }
        consume_queue!(instantiate(row.attributes)) if row
      end
    end

    def refresh_and_consolidate!(filter)
      with_consolidation_lock(filter.id) do
        filter.reload
        consume_queue!(filter)
      end
    end

    def where(account_id:)
      Collection.new(account_id)
    end

    def exists?(id: nil, account_id: nil)
      if id
        !read { |db| AccountReachFilterQueries::IdExists.call(db, id:) }.nil?
      elsif account_id
        !read { |db| AccountReachFilterQueries::IdForAccount.call(db, account_id:) }.nil?
      else
        false
      end
    end

    def count
      read { |db| AccountReachFilterQueries::Count.call(db) }
    end

    private

    def with_consolidation_lock(id, &block)
      with_redis_lock("consolidate_account_reach_filter:#{id}", autorelease: 5.minutes, &block)
    end

    def queue_key(id)
      "account_reach:#{id}:to_add"
    end

    def consume_queue!(filter)
      with_redis do |redis|
        loop do
          domains = redis.spop(queue_key(filter.id), BATCH_SIZE)
          break if domains.blank?

          filter.add(*domains)
        end
      end

      filter.save!
    end
  end

  validates :account_id, presence: true

  def account
    assigned_association(:account) || (account_id ? Account.find_by(id: account_id) : nil)
  end

  def account=(record)
    remember_association(:account, record)
    self.account_id = record&.id
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    @bloom_filters = nil
    @bloom_dirty = false
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
    set_salt
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    @destroyed = false
    @bloom_filters = nil
    @bloom_dirty = false
    attributes.each { |key, value| self[key] = value if COLUMN_NAMES.include?(key) }
    @original_attributes = current_attributes
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end

  def bloom_filter=(value)
    @bloom_filters = nil
    self[:bloom_filter] = value
  end

  def bloom_filters
    @bloom_filters ||= BloomFilterSerializer.load(self[:bloom_filter])
  end

  def bloom_filters=(value)
    @bloom_filters = value
    self[:bloom_filter] = BloomFilterSerializer.dump(value)
  end

  def current_attributes
    COLUMN_NAMES.index_with { |name| self[name] }
  end

  def attributes
    current_attributes
  end

  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed

  def changed?
    @bloom_dirty || @original_attributes != current_attributes
  end

  def saturated? = !!self[:saturated]

  def add(*hosts)
    return if saturated? || hosts.empty?

    bloom_filters << BloomFit.new(capacity: BLOOM_FILTER_TARGET_CAPACITIES.first, false_positive_rate: TARGET_FALSE_POSITIVE_RATE) if bloom_filters.empty?

    next_filter_class = bloom_filters.size
    threshold = ((next_filter_class >= BLOOM_FILTER_TARGET_CAPACITIES.size ? TARGET_SATURATION_FALSE_POSITIVE_RATE : TARGET_FALSE_POSITIVE_RATE)**(1.0 / bloom_filters.last.k)) * bloom_filters.last.m

    hosts.each do |host|
      next if include?(host)

      bloom_filters.last.add("#{salt}:#{host}")
      @bloom_dirty = true
      next if bloom_filters.last.set_bits < threshold

      if next_filter_class < BLOOM_FILTER_TARGET_CAPACITIES.size
        bloom_filters << BloomFit.new(capacity: BLOOM_FILTER_TARGET_CAPACITIES[next_filter_class], false_positive_rate: TARGET_FALSE_POSITIVE_RATE)

        next_filter_class = bloom_filters.size
        threshold = ((next_filter_class >= BLOOM_FILTER_TARGET_CAPACITIES.size ? TARGET_SATURATION_FALSE_POSITIVE_RATE : TARGET_FALSE_POSITIVE_RATE)**(1.0 / bloom_filters.last.k)) * bloom_filters.last.m
      else
        self.saturated = true
        self.bloom_filters = []
        save!
        break
      end
    end
  end

  def include?(host)
    return true if saturated?

    bloom_filters.any? { |filter| filter.include?("#{salt}:#{host}") }
  end

  def filter_inboxes(inboxes)
    return inboxes if destroyed? || saturated?

    if persisted?
      raise 'AccountReachFilter changes need to be performed with a lock' if changed?

      self.class.refresh_and_consolidate!(self)
    end

    return inboxes if saturated?
    return [] if bloom_filters.all?(&:blank?)

    inboxes.filter do |url|
      include?(Addressable::URI.parse(url).normalized_host)
    rescue Addressable::URI::InvalidURIError, IDN::Idna::IdnaError
      # An invalid URL is not proof that its server never saw the actor.
      true
    end
  end

  def save(**options)
    persist_assigned_association(:account, :account_id)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    return insert_record if new_record?
    return true unless changed?

    update_record
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update!(saturated:)
    self.saturated = saturated
    save!
  end

  def reload
    return self if new_record?

    row = self.class.read { |db| AccountReachFilterQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountReachFilter with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def destroy
    return false if @destroyed

    self.class.write { |db| AccountReachFilterQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy

  def ==(other)
    other.instance_of?(self.class) && id.present? && other.id == id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end

  private

  def set_salt
    self.salt ||= SecureRandom.alphanumeric(4)
  end

  def serialized_bloom_filter
    @bloom_filters ? BloomFilterSerializer.dump(@bloom_filters) : self[:bloom_filter]
  end

  def bloom_filter_hex
    serialized_bloom_filter&.unpack1('H*')
  end

  def insert_record
    set_salt
    self.created_at ||= Time.current.floor(6)
    self.updated_at ||= Time.current.floor(6)
    binds = insert_binds
    row = self.class.write do |db|
      if id.present?
        AccountReachFilterQueries::InsertWithId.call(db, **binds.merge(id: id))
      else
        AccountReachFilterQueries::Insert.call(db, **binds)
      end
    end
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self[:bloom_filter] = serialized_bloom_filter
    @bloom_dirty = false
    @original_attributes = current_attributes
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      AccountReachFilterQueries::UpdateAll.call(
        db,
        account_id: account_id,
        bloom_filter_hex: bloom_filter_hex,
        salt: salt,
        saturated: saturated?,
        updated_at: updated_at,
        id: id
      )
    end
    self.updated_at = row&.updated_at || updated_at
    self[:bloom_filter] = serialized_bloom_filter
    @bloom_dirty = false
    @original_attributes = current_attributes
    @new_record = false
    true
  end

  def insert_binds
    {
      account_id: account_id,
      bloom_filter_hex: bloom_filter_hex,
      salt: salt,
      saturated: saturated?,
      created_at: created_at,
      updated_at: updated_at,
    }
  end
end
