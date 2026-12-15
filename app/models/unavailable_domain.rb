# frozen_string_literal: true

# == Schema Information
#
# Table name: unavailable_domains
#
#  id         :bigint(8)        not null, primary key
#  domain     :string           default(""), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#

# Replacement for the retired UnavailableDomain ActiveRecord model. Reads and
# writes are named statements in UnavailableDomainQueries.
class UnavailableDomain
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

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

  attribute :id, :integer, limit: 8
  attribute :domain, :string, default: ''
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  before_validation :normalize_domain
  validates :domain, presence: true
  validate :domain_uniqueness

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def for_domain(domain)
      row = read { |db| UnavailableDomainQueries::FindByDomain.call(db, domain:) }
      from_row(row) if row
    end

    def unavailable?(domain)
      read { |db| !UnavailableDomainQueries::ExistsByDomain.call(db, domain:).nil? }
    end

    def find(id)
      cast = cast_id(id)
      if cast && ID_RANGE.cover?(cast)
        row = read { |db| UnavailableDomainQueries::Find.call(db, id: cast) }
        return from_row(row) if row
      end

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UnavailableDomain with 'id'=#{id.inspect}"
    end

    def domains
      read { |db| UnavailableDomainQueries::Domains.call(db) }
    end

    def matching_domains(domains)
      return [] if domains.empty?

      read { |db| UnavailableDomainQueries::MatchingDomains.call(db, domains:) }
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end

    def from_row(row)
      record = new(id: row.id, domain: row.domain, created_at: row.created_at, updated_at: row.updated_at)
      record.send(:mark_persisted)
      record
    end

    def cast_id(value)
      ID_TYPE.cast(value)
    rescue ActiveModel::RangeError
      nil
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
      target = PG_ERRORS.find { |pg_class, _| pg_class === e }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  def save
    return false unless valid?

    insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def destroy
    return self unless persisted?

    self.class.transaction do |db, transaction|
      UnavailableDomainQueries::Delete.call(db, id: id)
      transaction.after_commit { Rails.cache.delete('unavailable_domains') }
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| UnavailableDomainQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find UnavailableDomain with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @new_record = false
    @destroyed = false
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

  def to_param
    id&.to_s
  end

  def to_log_human_identifier
    domain
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  private

  def normalize_domain
    self.domain = TagManager.instance.normalize_domain(domain)
  rescue Addressable::URI::InvalidURIError
    errors.add(:domain, :invalid)
  end

  def domain_uniqueness
    return if errors.any? || domain.blank?

    row = self.class.read { |db| UnavailableDomainQueries::FindByDomain.call(db, domain: domain) }
    errors.add(:domain, :taken) if row && row.id != id
  end

  def assign_row(row)
    self.id = row.id
    self.domain = row.domain
    self.created_at = row.created_at
    self.updated_at = row.updated_at
  end

  def mark_persisted
    @new_record = false
    @destroyed = false
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now
    row = self.class.transaction do |db, transaction|
      inserted = UnavailableDomainQueries::Insert.call(
        db,
        domain: domain,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
      transaction.after_commit { Rails.cache.delete('unavailable_domains') }
      inserted
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    true
  end
end
