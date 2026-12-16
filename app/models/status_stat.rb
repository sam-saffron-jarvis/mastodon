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
    def for_status(status_id)
      row = read { |db| StatusGraphQueries::StatusStatForStatus.call(db, status_id:) }
      instantiate(row.to_h) if row
    end

    def find_one(id)
      cast = cast_id(id)
      row = (read { |db| StatusGraphQueries::StatusStatById.call(db, id: cast) } if cast)
      return instantiate(row.to_h.stringify_keys) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find StatusStat with 'id'=#{id.inspect}"
    end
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

  # A loaded counter is a snapshot. Only send changed counts, and do not
  # import unrelated values from RETURNING into that snapshot.
  def store_counts
    return false unless status_id && valid?
    return true unless changed?

    now = Time.current.getutc.floor(6)
    self.created_at ||= now
    self.updated_at = now unless updated_at && changes.key?('updated_at')
    if new_record?
      row = self.class.write { |db| StatusGraphQueries::InsertStatusStat.call(db, **counter_values, status_id:, created_at:) }
      assign_attributes(row.to_h)
    else
      write_counts(changes.keys.map(&:to_sym) - %i(id created_at status_id))
    end
    mark_persisted
    @status&.preload_status_stat(self)
    true
  end

  def write_counts(columns)
    values = counter_values
    raise ArgumentError, 'Unsupported status stat columns' unless (columns - values.keys).empty?

    flags = values.keys.to_h { |key| [:"write_#{key}", columns.include?(key)] }
    row = self.class.write { |db| StatusGraphQueries::UpdateStatusStat.call(db, id:, **values, **flags) }
    columns.each { |key| self[key] = row.public_send(key) } if row
    row
  end

  private

  def counter_values
    attributes.symbolize_keys.except(:id, :status_id, :created_at)
  end

  def reset_association_caches_for_reload
    remove_instance_variable(:@status) if defined?(@status)
  end

  def clamp_untrusted_counts
    self.untrusted_favourites_count = untrusted_favourites_count.to_i.clamp(0, MAX_UNTRUSTED_COUNT) if untrusted_favourites_count.present?
    self.untrusted_reblogs_count = untrusted_reblogs_count.to_i.clamp(0, MAX_UNTRUSTED_COUNT) if untrusted_reblogs_count.present?
  end
end
