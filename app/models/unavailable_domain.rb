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

    def domain_variants(domain)
      segments = domain.to_s.split('.')
      Array.new(segments.size) { |i| segments[i..].join('.') }
    end

    def find_by(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      row = if attributes.key?(:id)
              id = cast_id(attributes[:id])
              return nil unless id && ID_RANGE.cover?(id)

              read { |db| UnavailableDomainQueries::Find.call(db, id: id) }
            elsif attributes.key?(:domain)
              read { |db| UnavailableDomainQueries::FindByDomain.call(db, domain: attributes[:domain]) }
            end
      from_row(row) if row
    end

    def exists?(attributes = nil, **keywords)
      attributes = (attributes || {}).merge(keywords).symbolize_keys
      if attributes.key?(:domain)
        read { |db| !UnavailableDomainQueries::ExistsByDomain.call(db, domain: attributes[:domain]).nil? }
      elsif attributes.key?(:id)
        !find_by(id: attributes[:id]).nil?
      else
        false
      end
    end

    def find(id)
      record = find_by(id: id)
      return record if record

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find UnavailableDomain with 'id'=#{id.inspect}"
    end

    def where(attributes = {})
      Collection.new.tap { |c| c.apply_where(attributes) }
    end

    def pluck(column)
      raise ArgumentError, "Unsupported pluck column: #{column}" unless column.to_sym == :domain

      read { |db| UnavailableDomainQueries::Domains.call(db) }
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

  class Collection
    include Enumerable

    def initialize
      @filters = {}
      @order = nil
    end

    def apply_where(attributes)
      attributes.to_h.symbolize_keys.each do |key, value|
        case key
        when :domain
          @filters[:domains] = Array(value)
        when :id
          @filters[:ids] = Array(value).map(&:to_i)
        else
          raise ArgumentError, "Unsupported UnavailableDomain.where key: #{key.inspect}"
        end
      end
      self
    end

    def order(attributes = {})
      @order = attributes[:id]&.to_s
      self
    end

    def pluck(column)
      raise ArgumentError, "Unsupported pluck column: #{column}" unless column.to_sym == :domain

      rows = load
      rows.map(&:domain)
    end

    def delete_all
      rows = to_a
      return 0 if rows.empty?

      UnavailableDomain.transaction do |db|
        rows.sum { |row| UnavailableDomainQueries::Delete.call(db, id: row.id) }
      end
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @loaded ||= load
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def load
      parts = []
      args = {}
      if @filters.key?(:domains)
        parts << :domain
        args[:domains] = @filters[:domains]
      end
      if @filters.key?(:ids)
        parts << :id
        args[:ids] = @filters[:ids]
      end
      parts << :descending if @order == 'desc'
      parts << :ascending if @order == 'asc'
      rows = UnavailableDomain.read { |db| UnavailableDomainQueries::Rows.variant(*parts).call(db, **args) }
      rows.map { |row| UnavailableDomain.from_row(row) }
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
