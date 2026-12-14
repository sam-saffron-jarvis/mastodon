# frozen_string_literal: true

# == Schema Information
#
# Table name: instance_moderation_notes
#
#  id         :bigint(8)        not null, primary key
#  content    :text
#  domain     :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  account_id :bigint(8)        not null
#

# Replacement for the retired InstanceModerationNote ActiveRecord model. It is
# the same form object the admin controllers and views already used, but every
# read and write is a named statement in InstanceModerationNoteQueries.
#
# The retired callbacks are preserved: DomainNormalizable normalized the domain
# before validation, DomainMaterializable refreshed the instances view and
# recorded the subdomain in Redis only after the outermost commit, and
# `belongs_to :account` autosaved a new associated account before the INSERT.
# The `has_many ... dependent: :destroy` association on Account still destroys
# the rows one by one; see `.delete_for_account`.
class InstanceModerationNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks
  extend Redisable

  CONTENT_SIZE_LIMIT = 2_000

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The int8 range the retired primary-key column accepted. `find` never
  # serialized out-of-range ids, so it reported RecordNotFound instead.
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

  ATTRIBUTE_NAMES = %w(id account_id content domain created_at updated_at).freeze

  DEFAULT_ATTRIBUTES = {
    'id' => nil,
    'account_id' => nil,
    'content' => nil,
    'domain' => nil,
    'created_at' => nil,
    'updated_at' => nil,
  }.freeze

  # Rails wraps these PostgreSQL failures in ActiveRecord errors; qsql passes
  # them through, so the translated class keeps controller/error behaviour.
  PG_ERRORS = {
    PG::UniqueViolation => Mastodon::Persistence::RecordNotUnique,
    PG::NotNullViolation => Mastodon::Persistence::NotNullViolation,
    PG::ForeignKeyViolation => Mastodon::Persistence::InvalidForeignKey,
    PG::CheckViolation => Mastodon::Persistence::CheckViolation,
    PG::ExclusionViolation => Mastodon::Persistence::ExclusionViolation,
    PG::NumericValueOutOfRange => Mastodon::Persistence::RangeError,
    PG::StringDataRightTruncation => Mastodon::Persistence::ValueTooLong,
    PG::TRSerializationFailure => Mastodon::Persistence::SerializationFailure,
    PG::TRDeadlockDetected => Mastodon::Persistence::Deadlocked,
    PG::QueryCanceled => Mastodon::Persistence::QueryCanceled,
  }.freeze

  # Column declaration order follows the retired table so #attributes keeps the
  # same shape for form and presenter callers. Active Record's datetime type
  # keeps the time-zone-aware value the views render.
  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :content, ActiveRecord::Type::Text.new
  attribute :created_at, ActiveRecord::Type::DateTime.new(precision: 6)
  attribute :domain, :string
  attribute :updated_at, ActiveRecord::Type::DateTime.new(precision: 6)

  # DomainNormalizable#normalize_domain ran before validation, before
  # `belongs_to :account`'s validations were declared.
  before_validation :normalize_domain

  # The order matches the retired model: the belongs_to `required` presence
  # check was declared before `validates :content`. A new associated account is
  # not part of `valid?`; Active Record's autosave validation short-circuits on
  # a manually assigned target, which the fetch below reproduces.
  validates :account, presence: { message: :required }
  validates :content, presence: true, length: { maximum: CONTENT_SIZE_LIMIT }
  validates :domain, presence: true, domain: true

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  # The retired association's lazy relation. Only the collection methods these
  # admin surfaces use are exposed, and the account preload stays a second
  # statement exactly as `includes(:account)` was.
  class Collection
    include Enumerable

    attr_reader :domain

    def initialize(domain, ordered: false)
      @domain = domain
      @ordered = ordered
    end

    # The retired association preloaded accounts in a separate statement. Every
    # read here does that, so the preload request is already satisfied.
    def includes(*)
      self
    end

    # The retired `chronological` scope.
    def chronological
      self.class.new(domain, ordered: true)
    end

    # `@instance.moderation_notes.new`: the association applied its foreign key.
    def new(attributes = {})
      InstanceModerationNote.new({ domain: domain }.merge(attributes))
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @to_a ||= InstanceModerationNote.rows_for_domain(domain, ordered: @ordered)
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size

    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash

    def inspect = to_a.inspect
  end

  class << self
    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Content can't be blank").
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    # `Instance#moderation_notes`.
    def for_domain(domain)
      Collection.new(domain)
    end

    def count
      read { |db| InstanceModerationNoteQueries::Count.call(db) }
    end

    # Preserve ActiveRecord's `find` contract, including its statement count:
    # a nil id raises without a statement, an out-of-int8-range integer never
    # reaches the database, a non-numeric string is bound as NULL, and an empty
    # array returns an empty array.
    def find(*args)
      expects_array = args.first.is_a?(Array)
      ids = expects_array ? args.first : args
      return [] if expects_array && ids.empty?

      ids = ids.compact.uniq
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} without an ID" if ids.empty?

      if ids.size == 1
        result = find_one(ids.first)
        expects_array ? [result] : result
      else
        find_some(ids)
      end
    end

    # Account's retired `has_many :instance_moderation_notes, dependent: :destroy`.
    # Stock loaded the association and destroyed each row inside the parent's
    # destroy transaction, so issue the same unsorted snapshot followed by one
    # DELETE per id.
    def delete_for_account(account_id)
      ids = read { |db| InstanceModerationNoteQueries::IdsForAccount.call(db, account_id: account_id) }
      return if ids.empty?

      write { |db| ids.sum { |id| InstanceModerationNoteQueries::Delete.call(db, id: id) } }
    end

    # DomainMaterializable#refresh_instances_view, called after commit.
    def materialize(domain)
      return if domain.nil? || Instance.exists?(domain: domain)

      Instance.refresh
      second_and_top_level_domain = PublicSuffix.domain(domain, ignore_private: true)
      with_redis do |redis|
        key = "unique_subdomains_for:#{second_and_top_level_domain}"
        redis.pfadd(key, domain)
        redis.expire(key, 1.minute.seconds)
      end
    end

    # The ordered/unordered read plus the `includes(:account)` preload statement.
    def rows_for_domain(domain, ordered:)
      rows = read do |db|
        if ordered
          InstanceModerationNoteQueries::ForDomainChronological.call(db, domain: domain)
        else
          InstanceModerationNoteQueries::ForDomain.call(db, domain: domain)
        end
      end
      accounts = preload_accounts(rows)
      rows.map { |row| from_row(row, accounts[row.account_id]) }
    end

    def from_row(row, account = nil)
      record = new(
        id: row.id,
        account_id: row.account_id,
        content: row.content,
        domain: row.domain,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:assign_account, account)
      record.send(:mark_persisted)
      record
    end

    private

    def find_one(id)
      raw = id.respond_to?(:id) ? id.id : id
      cast_id = ID_TYPE.cast(raw)
      # Stock serialized a non-numeric string to NULL and still queried; an
      # integer outside the int8 range never reached PostgreSQL.
      out_of_range = cast_id.nil? ? numeric?(raw) : !ID_RANGE.cover?(cast_id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{raw.inspect}" if out_of_range

      row = read { |db| InstanceModerationNoteQueries::Find.call(db, id: cast_id) }
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{raw.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ID_TYPE.cast(id) }
      in_range = cast_ids.select { |id| id && ID_RANGE.cover?(id) }
      rows = if in_range.empty?
               []
             else
               read { |db| InstanceModerationNoteQueries::FindMany.call(db, ids: in_range) }
             end

      return rows.map { |row| from_row(row) } if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end

    def numeric?(value)
      value.is_a?(String) && value.match?(/\A\s*-?\d+\s*\z/)
    end

    def preload_accounts(rows)
      ids = rows.filter_map(&:account_id).uniq
      return {} if ids.empty?

      # Account is not retired; this is the same statement `includes(:account)`
      # issued.
      Account.where(id: ids).index_by(&:id)
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(&block)
      translate_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  # A caller may assign either the record or the foreign key.
  def account=(value)
    self.account_id = value&.id
    assign_account(value)
  end

  # `belongs_to :account`: a nil id answers without a statement, otherwise the
  # record is loaded once and cached, as Active Record did.
  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    assign_account(Account.find_by(id: account_id))
  end

  def save
    return false unless valid?

    insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  # The retired model had no destroy callbacks, so this is the primary-key
  # DELETE inside a transaction, and a missing row is a no-op.
  def destroy!
    unless persisted?
      @destroyed = true
      return self
    end

    self.class.send(:transaction) do |db|
      InstanceModerationNoteQueries::Delete.call(db, id: id)
    end
    @destroyed = true
    reset_changes
    self
  end

  def destroy
    destroy!
  end

  def reload
    if id.nil?
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"instance_moderation_notes\".\"id\" IS NULL]"
    end

    row = self.class.send(:read) { |db| InstanceModerationNoteQueries::Find.call(db, id: id) }
    unless row
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"instance_moderation_notes\".\"id\" = $1]"
    end

    assign_row(row)
    assign_account(nil)
    @new_record = false
    @destroyed = false
    errors.clear
    reset_changes
    self
  end

  def persisted?
    !(@new_record || @destroyed)
  end

  def new_record?
    @new_record
  end

  def destroyed?
    @destroyed
  end

  # ActiveRecord's URL contract keys off the id, not persisted?.
  def to_param
    id&.to_s
  end

  # SimpleForm asks whether a form object has an attribute before it consults
  # the declared type. ActiveModel::Attributes supplies the type lookup but not
  # this predicate, and without it simple_form renders the text column as an
  # <input> instead of the stock <textarea>.
  def has_attribute?(name) # rubocop:disable Naming/PredicatePrefix
    self.class.attribute_types.key?(name.to_s)
  end

  def type_for_attribute(name)
    self.class.type_for_attribute(name.to_s)
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def changed?
    changes.any?
  end

  def changes
    baseline = @original_attributes || DEFAULT_ATTRIBUTES

    current_attributes.each_with_object({}) do |(name, value), changed|
      before = baseline[name]
      # Active Record's dirty baseline for an assigned primary key on a new
      # record is 0, while a new record that never had an id is unchanged.
      before = 0 if name == 'id' && before.nil? && !value.nil?
      changed[name] = [before, value] unless before == value
    end
  end

  private

  # DomainNormalizable#normalize_domain, including the error it added when
  # normalization raised.
  def normalize_domain
    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError
    errors.add(:domain, :invalid)
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now
    inserted = false

    self.class.send(:transaction) do |db, transaction|
      # `belongs_to :account` autosaved a new associated account before the
      # owner row, inside the owner's transaction. When that save fails the
      # retired model did not abort the owner INSERT: the foreign key stayed
      # NULL and PostgreSQL raised the not-null violation.
      autosave_account

      self.id = InstanceModerationNoteQueries::Insert.call(
        db,
        account_id: account_id,
        content: content,
        created_at: created_at&.floor(6),
        domain: domain,
        updated_at: updated_at&.floor(6)
      )
      transaction.after_commit { InstanceModerationNote.materialize(domain) }
      inserted = true
    end

    return false unless inserted

    @new_record = false
    @destroyed = false
    reset_changes
    true
  end

  def autosave_account
    return unless @account&.new_record?

    # Active Record assigned the new primary key to the foreign key once the
    # associated record had been saved.
    self.account_id = @account.id if @account.save
  end

  def assign_account(value)
    @account = value
  end

  def assign_row(row)
    self.id = row.id
    self.account_id = row.account_id
    self.content = row.content
    self.domain = row.domain
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
    reset_changes
  end

  def reset_changes
    @original_attributes = current_attributes
  end

  def current_attributes
    ATTRIBUTE_NAMES.index_with { |name| public_send(name) }
  end
end
