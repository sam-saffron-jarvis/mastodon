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
# Account teardown explicitly removes this author’s notes; individual note
# deletion has no callbacks.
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

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :content, :string
  attribute :created_at, ActiveModel::Type::DateTime.new(precision: 6)
  attribute :domain, :string
  attribute :updated_at, ActiveModel::Type::DateTime.new(precision: 6)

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

  class << self
    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Content can't be blank").
    def i18n_scope = :activerecord

    def count
      with_db { |db| InstanceModerationNoteQueries::Count.call(db) }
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

    def delete_for_account(account_id)
      with_db { |db| InstanceModerationNoteQueries::DeleteForAccount.call(db, account_id:) }
    end

    # DomainMaterializable#refresh_instances_view, called after commit.
    def materialize(domain)
      return if domain.nil? || Instance.known_domain?(domain)

      Instance.refresh
      second_and_top_level_domain = PublicSuffix.domain(domain, ignore_private: true)
      with_redis do |redis|
        key = "unique_subdomains_for:#{second_and_top_level_domain}"
        redis.pfadd(key, domain)
        redis.expire(key, 1.minute.seconds)
      end
    end

    # Chronological notes with the authors loaded once for the instance page.
    def for_domain(domain)
      rows = with_db { |db| InstanceModerationNoteQueries::ForDomainChronological.call(db, domain:) }
      accounts = preload_accounts(rows)
      rows.map { |row| from_row(row, accounts[row.account_id]) }
    end

    private

    def from_row(row, author = nil)
      new(row.to_h).tap do |note|
        note.account = author if author
        note.send(:mark_persisted)
      end
    end

    def find_one(id)
      raw = id.respond_to?(:id) ? id.id : id
      cast_id = ID_TYPE.cast(raw)
      # Stock serialized a non-numeric string to NULL and still queried; an
      # integer outside the int8 range never reached PostgreSQL.
      out_of_range = cast_id.nil? ? numeric?(raw) : !ID_RANGE.cover?(cast_id)
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{raw.inspect}" if out_of_range

      row = with_db { |db| InstanceModerationNoteQueries::Find.call(db, id: cast_id) }
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{raw.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ID_TYPE.cast(id) }
      in_range = cast_ids.select { |id| id && ID_RANGE.cover?(id) }
      rows = if in_range.empty?
               []
             else
               with_db { |db| InstanceModerationNoteQueries::FindMany.call(db, ids: in_range) }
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

      Account.by_ids(ids).index_by(&:id)
    end

    def with_db(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def transaction(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.transaction(connection_owner: ApplicationRecord, &block) }
    end
  end

  # A caller may assign either the record or the foreign key.
  def account=(value)
    self.account_id = value&.id
    @account = value
  end

  # `belongs_to :account`: a nil id answers without a statement, otherwise the
  # record is loaded once and cached, as Active Record did.
  def account
    return @account if @account && @account.id == account_id

    @account = account_id && Account.find_by(id: account_id)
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
    @persisted = false
    @destroyed = true
    self
  end

  def persisted? = @persisted == true
  def new_record? = !persisted? && !destroyed?
  def destroyed? = @destroyed == true

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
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

    inserted = self.class.send(:transaction) do |db, transaction|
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
      true
    end

    return false unless inserted

    mark_persisted
    true
  end

  def autosave_account
    return unless @account&.new_record?

    # Active Record assigned the new primary key to the foreign key once the
    # associated record had been saved.
    self.account_id = @account.id if @account.save
  end

  def mark_persisted
    @persisted = true
    @destroyed = false
  end
end
