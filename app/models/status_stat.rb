# frozen_string_literal: true

# == Schema Information
#
# Table name: status_stats
#
#  id                         :bigint(8)        not null, primary key
#  favourites_count           :bigint(8)        default(0), not null
#  quotes_count               :bigint(8)        default(0), not null
#  reblogs_count              :bigint(8)        default(0), not null
#  replies_count              :bigint(8)        default(0), not null
#  untrusted_favourites_count :bigint(8)
#  untrusted_reblogs_count    :bigint(8)
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  status_id                  :bigint(8)        not null
#
class StatusStat
  include StatusGraph::Record

  MAX_UNTRUSTED_COUNT = 100_000_000

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  attribute :id, I
  attribute :status_id, I
  attribute :favourites_count, I, default: 0
  attribute :quotes_count, I, default: 0
  attribute :reblogs_count, I, default: 0
  attribute :replies_count, I, default: 0
  attribute :untrusted_favourites_count, I
  attribute :untrusted_reblogs_count, I
  attribute :created_at, T
  attribute :updated_at, T

  validates :status, presence: true

  before_validation :clamp_untrusted_counts

  class << self
    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      yield record if block_given?
      record.save!
      record
    end

    def count
      read { |db| StatusGraphQueries::CountStatusStats.call(db) }
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:status_id]
        cast = cast_id(attrs[:status_id])
        return unless cast

        row = read { |db| StatusGraphQueries::StatusStatForStatus.call(db, status_id: cast) }
        return row && instantiate(row.to_h.stringify_keys)
      end
      super
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::StatusStatById.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusStat with 'id'=#{id.inspect}"
    end

    def find_by_status_id(status_id)
      return unless status_id

      row = read { |db| StatusGraphQueries::StatusStatForStatus.call(db, status_id: status_id) }
      row && instantiate(row.to_h.stringify_keys)
    end

    def where(attributes)
      attrs = attributes.to_h.symbolize_keys
      raise ArgumentError, "Unsupported StatusStat condition: #{attributes.inspect}" unless attrs.keys.in?([[:id], [:status_id]])

      Status::Collection.new { [find_by(attrs)].compact }
    end

    def native_quote_counter_available? = false
    def standalone_quote_counter_enabled? = false
    def try_standalone_quote_counter(_status) = nil
  end

  def status
    return @status if defined?(@status) && matches_foreign_key?(@status, :status_id)

    @status = status_id && Status.find_by(id: status_id)
  end

  def status=(record)
    @status = record
    self.status_id = record&.id
  end

  def preload_status(record)
    @status = record
    self
  end

  def replies_count = [self[:replies_count], 0].max
  def reblogs_count = [self[:reblogs_count], 0].max
  def favourites_count = [self[:favourites_count], 0].max
  def quotes_count = [self[:quotes_count], 0].max

  def save(**options)
    validate = options.fetch(:validate, true)
    now = Time.now.utc
    self.created_at ||= now
    self.updated_at = now
    return false if validate && !valid?

    row = self.class.write do |db|
      if new_record?
        persist_belongs_to_records!([@status])
        self.status_id = @status.id if @status
        StatusGraphQueries::InsertStatusStat.call(db, **binds)
      else
        write_columns(db, changes.keys)
      end
    end
    return false unless row

    assign_attributes(row.to_h)
    mark_persisted
    @status&.preload_status_stat(self)
    true
  rescue PG::Error => e
    translated = StatusGraph::Record::PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
    raise translated, "#{e.class}: #{e.message}" if translated

    raise
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  def update_column(name, value)
    update_columns(name => value)
  end

  def update_columns(attributes)
    raise Mastodon::Persistence::RecordNotSaved, 'Cannot update unsaved status stats' unless persisted?

    columns = attributes.keys.map(&:to_s)
    allowed = binds.keys.map(&:to_s) - %w(status_id created_at)
    raise ArgumentError, 'Unsupported status stat columns' unless (columns - allowed).empty?
    return true if columns.empty?

    assign_attributes(attributes)
    row = self.class.write { |db| write_columns(db, columns) }
    return false unless row

    columns.each do |column|
      self[column] = row.public_send(column)
      @saved_snapshot[column] = self[column].deep_dup
    end
    true
  end

  def destroy
    self.class.write { |db| StatusGraphQueries::DeleteStatusStat.call(db, id: id) } if persisted?
    mark_destroyed
    self
  end

  private

  def reset_association_caches_for_reload
    remove_instance_variable(:@status) if defined?(@status)
  end

  def write_columns(db, columns)
    attrs = binds.except(:status_id, :created_at)
    changed = attrs.keys.index_with { |key| columns.include?(key.to_s) }
    flags = changed.transform_keys { |key| :"write_#{key}" }
    StatusGraphQueries::UpdateStatusStat.call(db, id: id, **attrs, **flags)
  end

  def binds
    {
      status_id: status_id, replies_count: self[:replies_count], favourites_count: self[:favourites_count],
      reblogs_count: self[:reblogs_count], quotes_count: self[:quotes_count],
      untrusted_favourites_count: untrusted_favourites_count, untrusted_reblogs_count: untrusted_reblogs_count,
      created_at: created_at&.getutc&.floor(6), updated_at: updated_at&.getutc&.floor(6),
    }
  end

  def clamp_untrusted_counts
    self.untrusted_favourites_count = untrusted_favourites_count.to_i.clamp(0, MAX_UNTRUSTED_COUNT) if untrusted_favourites_count.present?
    self.untrusted_reblogs_count = untrusted_reblogs_count.to_i.clamp(0, MAX_UNTRUSTED_COUNT) if untrusted_reblogs_count.present?
  end
end
