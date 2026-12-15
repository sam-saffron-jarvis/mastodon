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
  UPDATE_LABEL = 'Announcements::Queries::Update'.freeze
  DELETE_LABEL = 'Announcements::Queries::Delete'.freeze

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
      row = read { |db| Announcements::Queries::Find.call(db, id:) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}" unless row

      from_row(row)
    end

    def find_published!(id)
      row = read { |db| Announcements::Queries::FindPublished.call(db, id:) }
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}" unless row

      from_row(row)
    end

    def exists?(id)
      !id.nil? && read { |db| Announcements::Queries::Exists.call(db, id:) }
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
  end

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    attrs = attributes.respond_to?(:to_h) ? attributes.to_h : (attributes || {})
    super(attrs)
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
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
    update!(published: true, published_at: Time.now.utc, scheduled_at: nil)
  end

  def unpublish!
    update!(published: false, scheduled_at: nil)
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

  def reactions(account = nil, source: nil)
    return [] unless reactions_allowed

    AnnouncementReactions.counts(announcement_id: id, account_id: account&.id, source:)
  end

  def scope_for_notification
    User.confirmed.joins(:account).merge(Account.without_suspended)
  end

  def mark_notified!
    row = self.class.write('Announcements::Queries::MarkNotified') do |db|
      Announcements::Queries::MarkNotified.call(db, id:, now: Time.now.utc)
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    self.notification_sent_at = row.notification_sent_at
    self.updated_at = row.updated_at
  end

  def save
    return false unless valid?

    save!
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!
    apply_create_defaults! if new_record?
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        Announcements::Queries::Insert.call(
          db, all_day: all_day? ? true : false, ends_at:, notification_sent_at:,
              published: published? ? true : false, published_at:, scheduled_at:, starts_at:,
              status_ids: status_ids, text: text.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        Announcements::Queries::Update.call(
          db, id:, all_day: all_day? ? true : false, ends_at:, notification_sent_at:,
              published: published? ? true : false, published_at:, scheduled_at:, starts_at:,
              status_ids: status_ids, text: text.to_s, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def update(attributes = nil, **keywords)
    attrs = attributes.nil? ? keywords : (keywords.empty? ? attributes : attributes.to_h.merge(keywords))
    assign_attributes(attrs)
    save
  end

  def update!(attributes = nil, **keywords)
    update(attributes, **keywords) || raise(Mastodon::Persistence::RecordInvalid.new(self))
  end

  def destroy
    return if new_record? || @destroyed

    AnnouncementMutes.delete_for_announcement(id)
    AnnouncementReactions.delete_for_announcement(id)
    self.class.write(DELETE_LABEL) { |db| Announcements::Queries::Delete.call(db, id:) }
    @destroyed = true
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

  def mark_persisted!
    @new_record = false
  end

  def apply_create_defaults!
    return unless scheduled_at.blank? || scheduled_at.past?

    self.published = true
    self.published_at = Time.now.utc
  end
end
