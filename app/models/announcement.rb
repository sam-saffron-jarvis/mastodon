# frozen_string_literal: true

# == Schema Information
#
# Table name: announcements
#
#  id                   :bigint(8)        not null, primary key
#  all_day              :boolean          default(FALSE), not null
#  ends_at              :datetime
#  notification_sent_at :datetime
#  published            :boolean          default(FALSE), not null
#  published_at         :datetime
#  scheduled_at         :datetime
#  starts_at            :datetime
#  status_ids           :bigint(8)        is an Array
#  text                 :text             default(""), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#
# Plain ActiveModel replacement for the retired Announcement AR model.
class Announcement
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Serialization
  extend ActiveModel::Naming

  INSERT_LABEL = 'Announcements::Queries::Insert'.freeze
  EDITABLE_FIELDS = %w(all_day ends_at starts_at scheduled_at text).freeze
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  attribute :id, :integer, limit: 8
  attribute :all_day, :boolean, default: false
  attribute :ends_at, ActiveModel::Type::DateTime.new
  attribute :notification_sent_at, ActiveModel::Type::DateTime.new
  attribute :published, :boolean, default: false
  attribute :published_at, ActiveModel::Type::DateTime.new
  attribute :scheduled_at, ActiveModel::Type::DateTime.new
  attribute :starts_at, ActiveModel::Type::DateTime.new
  attribute :status_ids
  attribute :text, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :text, presence: true
  validates :starts_at, presence: true, if: :ends_at?
  validates :ends_at, presence: true, if: :starts_at?

  class << self
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def instantiate(attributes)
      record = new(attributes)
      record.send(:mark_persisted!)
      record
    end

    def from_row(row)
      instantiate(row.to_h)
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

    def published
      read { |db| Announcements::Queries::Published.call(db) }.map { |row| from_row(row) }
    end

    def unpublished
      read { |db| Announcements::Queries::Unpublished.call(db) }.map { |row| from_row(row) }
    end

    def chronological
      read { |db| Announcements::Queries::Chronological.call(db) }.map { |row| from_row(row) }
    end

    def reverse_chronological
      read { |db| Announcements::Queries::ReverseChronological.call(db) }.map { |row| from_row(row) }
    end

    def find(id)
      cast = cast_id(id)
      row = read { |db| Announcements::Queries::Find.call(db, id: cast) } if cast
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}" unless row

      from_row(row)
    end

    def find_published!(id)
      cast = cast_id(id)
      row = read { |db| Announcements::Queries::FindPublished.call(db, id: cast) } if cast
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}" unless row

      from_row(row)
    end

    def exists?(id)
      cast = cast_id(id)
      !cast.nil? && read { |db| Announcements::Queries::Exists.call(db, id: cast) }
    end

    def any_published?
      read { |db| Announcements::Queries::AnyPublished.call(db) }
    end

    def count
      read { |db| Announcements::Queries::Count.call(db) }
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

    def cast_id(id)
      ID_TYPE.serialize(id)
    rescue ActiveModel::RangeError
      nil
    end
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    attrs = attributes.respond_to?(:to_h) ? attributes.to_h : (attributes || {})
    super(attrs)
  end

  def new_record? = @new_record == true
  def persisted? = !new_record? && !destroyed?
  def destroyed? = @destroyed == true

  def reload
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    mark_persisted!
    @destroyed = false
    @mentions = nil
    @statuses = nil
    @tags = nil
    @emojis = nil
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def published? = published == true
  def all_day? = all_day == true
  def ends_at? = ends_at.present?
  def starts_at? = starts_at.present?

  def notification_sent?
    notification_sent_at.present?
  end

  def to_log_human_identifier
    text
  end

  def publish!
    row = self.class.write('Announcements::Queries::Publish') { |db| Announcements::Queries::Publish.call(db, id:, now: Time.now.utc) }
    load_row!(row)
  end

  def unpublish!
    row = self.class.write('Announcements::Queries::Unpublish') { |db| Announcements::Queries::Unpublish.call(db, id:, now: Time.now.utc) }
    load_row!(row)
  end

  def mentions
    @mentions ||= Account.from_text(text)
  end

  def statuses
    @statuses ||= Status.find_many(status_ids || []).select(&:distributable?)
  end

  def tags
    @tags ||= Tag.find_or_create_by_names(Extractor.extract_hashtags(text))
  end

  def emojis
    @emojis ||= CustomEmoji.from_text(text)
  end

  def reactions_allowed
    !Rails.configuration.x.mastodon.disable_announcement_reactions
  end

  def reactions(account = nil)
    return [] unless reactions_allowed

    AnnouncementReactions.counts(announcement_id: id, account_id: account&.id)
  end

  def save
    return save_edits unless new_record?

    apply_create_defaults!
    return false unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      Announcements::Queries::Insert.call(
        db, all_day: all_day?, ends_at:, notification_sent_at:, published: published?, published_at:,
        scheduled_at:, starts_at:, status_ids:, text:, created_at: now, updated_at: now
      )
    end
    load_row!(row)
    true
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid.new(self) unless save

    self
  end

  def edit(fields)
    changes = fields.to_h.symbolize_keys
    unknown = changes.keys.map(&:to_s) - EDITABLE_FIELDS
    raise ArgumentError, "Not editable: #{unknown.join(', ')}" if unknown.any?

    assign_attributes(changes)
    save_edits
  end

  def update!(fields)
    edit(fields) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || destroyed?

    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, tx|
      AnnouncementMutes.delete_for_announcement(id)
      AnnouncementReactions.delete_for_announcement(id)
      raise Mastodon::Persistence::RecordNotFound if Announcements::Queries::Delete.call(db, id:).zero?

      @destroyed = true
      tx.after_rollback { @destroyed = false }
    end
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'Announcement was not destroyed')
  end

  def to_param
    id&.to_s
  end

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def save_edits
    return false unless valid?

    changed = EDITABLE_FIELDS.reject { |name| attributes.fetch(name) == @saved_fields.fetch(name) }
    return true if changed.empty?

    row = self.class.write('Announcements::Queries::Edit') do |db|
      Announcements::Queries::Edit.call(db, id:, changed:, all_day: all_day?, ends_at:, scheduled_at:, starts_at:, text:, now: Time.now.utc)
    end
    load_row!(row)
    true
  end

  def load_row!(row)
    raise Mastodon::Persistence::RecordNotFound unless row

    assign_attributes(row.to_h)
    @mentions = nil
    @statuses = nil
    @tags = nil
    @emojis = nil
    mark_persisted!
    self
  end

  def mark_persisted!
    @saved_fields = attributes.slice(*EDITABLE_FIELDS)
    @new_record = false
  end

  def apply_create_defaults!
    return unless scheduled_at.blank? || scheduled_at.past?

    self.published = true
    self.published_at = Time.now.utc
  end
end
