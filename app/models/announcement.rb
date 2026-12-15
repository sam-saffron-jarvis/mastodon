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

  INSERT_LABEL = 'AnnouncementQueries::Insert'.freeze
  UPDATE_LABEL = 'AnnouncementQueries::Update'.freeze
  DELETE_LABEL = 'AnnouncementQueries::Delete'.freeze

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

  class Collection
    include Enumerable

    def initialize(parts: [], binds: {}, order_part: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order_part = order_part
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      dup_collection.tap do |c|
        attrs.each do |key, value|
          case key
          when :id then c.parts << :id; c.binds[:id] = value.to_i
          when :published then c.parts << (value ? :published : :unpublished)
          when :scheduled_at then c.parts << :scheduled_at_lte; c.binds[:time] = value
          when :ends_at then c.parts << :ends_at_lte; c.binds[:time] = value
          else
            raise ArgumentError, "unsupported Announcement condition #{key.inspect}"
          end
        end
      end
    end

    def merge!(other)
      raise ArgumentError, 'Announcement merge requires a collection' unless other.is_a?(Collection)

      @parts.concat(other.parts)
      @binds.merge!(other.binds)
      @order_part = other.order_part if other.order_part
      self
    end

    def merge(other)
      dup_collection.tap { |c| c.merge!(other) }
    end

    def published
      dup_collection.tap { |c| c.parts << :published }
    end

    def unpublished
      dup_collection.tap { |c| c.parts << :unpublished }
    end

    def chronological
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, :order_chronological_asc) }
    end

    def reverse_chronological
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, :order_chronological_desc) }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self

    def find(id)
      record = Announcement.find(id)
      matches = @parts.none? || to_a.any? { |r| r.id == record.id }
      matches ? record : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}")
    end

    def page(number = 1, per: Kaminari.config.default_per_page)
      Kaminari.paginate_array(to_a, total_count: to_a.size).page(number).per(per)
    end

    def count(*args, &block)
      args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    end

    def to_a
      parts = @parts.dup
      parts << @order_part if @order_part
      rows = Announcement.read { |db| AnnouncementQueries::Collection.variant(*parts.uniq).call(db, **@binds) }
      rows.map { |row| Announcement.from_row(row) }
    end
    alias to_ary to_a

    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def exists?
      Announcement.read { |db| AnnouncementQueries::Exists.variant(*@parts.uniq).call(db, **@binds) }
    end

    def empty? = !exists?
    def size = to_a.size
    alias length size
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)

    protected

    attr_reader :parts, :binds, :order_part

    private

    def dup_collection
      Collection.new(parts: @parts, binds: @binds, order_part: @order_part)
    end
  end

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

    def all
      Collection.new
    end
    alias unscoped all

    def published
      Collection.new.published
    end

    def unpublished
      Collection.new.unpublished
    end

    def chronological
      Collection.new.chronological
    end

    def reverse_chronological
      Collection.new.reverse_chronological
    end

    def scheduled_due(time)
      Collection.new(parts: [:unpublished, :scheduled_at_lte], binds: { time: })
    end

    def ending_due(time)
      Collection.new(parts: [:published, :ends_at_lte], binds: { time: })
    end

    def where(conditions = {})
      Collection.new.where(conditions)
    end

    def find(id)
      row = read { |db| AnnouncementQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Announcement with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.key?(:id)
        row = read { |db| AnnouncementQueries::Find.call(db, id: attrs[:id]) }
        return row ? from_row(row) : nil
      end
      where(attrs).first
    end

    def exists?(id) = !id.nil? && where(id: id).exists?

    def count
      read { |db| AnnouncementQueries::Count.call(db) }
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
    row = self.class.write('AnnouncementQueries::MarkNotified') do |db|
      AnnouncementQueries::MarkNotified.call(db, id:, now: Time.now.utc)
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
        AnnouncementQueries::Insert.call(
          db, all_day: all_day? ? true : false, ends_at:, notification_sent_at:,
              published: published? ? true : false, published_at:, scheduled_at:, starts_at:,
              status_ids: status_ids, text: text.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        AnnouncementQueries::Update.call(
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
    self.class.write(DELETE_LABEL) { |db| AnnouncementQueries::Delete.call(db, id:) }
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
