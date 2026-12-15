# frozen_string_literal: true

# == Schema Information
#
# Table name: terms_of_services
#
#  id                   :bigint(8)        not null, primary key
#  changelog            :text             default(""), not null
#  effective_date       :date
#  notification_sent_at :datetime
#  published_at         :datetime
#  text                 :text             default(""), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#
# Plain ActiveModel replacement for the retired TermsOfService AR model.
class TermsOfService
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  NOTIFICATION_ACTIVITY_CUTOFF = 1.year.freeze

  INSERT_LABEL = 'TermsOfServiceQueries::Insert'.freeze
  UPDATE_LABEL = 'TermsOfServiceQueries::Update'.freeze
  DELETE_LABEL = 'TermsOfServiceQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :changelog, :string, default: ''
  attribute :effective_date, ActiveModel::Type::Date.new
  attribute :notification_sent_at, ActiveModel::Type::DateTime.new
  attribute :published_at, StatusGraph::Record::TimeType.new
  attribute :text, :string, default: ''
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :text, presence: true
  validates :changelog, :effective_date, presence: true, if: :published?
  validate :validate_effective_date_uniqueness
  validate :effective_date_cannot_be_in_the_past

  class Collection
    include Enumerable

    def initialize(parts: [], binds: {}, order_part: nil)
      @parts = parts.dup
      @binds = binds.dup
      @order_part = order_part
    end

    def published
      dup_collection.tap { |c| c.parts << :published }
    end

    def live
      dup_collection.tap { |c| c.parts << :live }
    end

    def upcoming
      dup_collection.tap { |c| c.parts << :upcoming }
    end

    def draft
      dup_collection.tap { |c| c.parts << :draft }
    end

    def order(ordering = {})
      key, dir = ordering.is_a?(Hash) ? ordering.first : [ordering, :asc]
      part = case [key.to_sym, dir.to_s]
             when [:effective_date, 'asc'] then :order_effective_asc
             when [:id, 'desc'] then :order_id_desc
             else :order_id_asc
             end
      dup_collection.tap { |c| c.instance_variable_set(:@order_part, part) }
    end

    def reorder(ordering = {})
      order(ordering)
    end

    def limit(value)
      dup_collection.tap { |c| c.parts << :limit; c.binds[:limit] = value.to_i }
    end

    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def all = self

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:effective_date]
        record = TermsOfService.find_by(effective_date: attrs[:effective_date])
        record && to_a.any? { |r| r.id == record.id } ? record : nil
      else
        to_a.find { |r| attrs.all? { |k, v| r.public_send(k) == v } }
      end
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find TermsOfService")
    end

    def pick(column)
      to_a.first&.public_send(column)
    end

    def pluck(*columns)
      to_a.map { |r| columns.size == 1 ? r.public_send(columns.first) : columns.map { |c| r.public_send(c) } }
    end

    def to_a
      parts = @parts.dup
      binds = @binds.dup
      order = @order_part
      order ||= :order_chronological_desc if parts.include?(:published) || parts.include?(:live)
      order ||= :order_effective_asc if parts.include?(:upcoming)
      order ||= :order_id_desc if parts.include?(:draft)
      parts << order if order
      rows = TermsOfService.read { |db| TermsOfServiceQueries::Collection.variant(*parts.uniq).call(db, **binds) }
      rows.map { |row| TermsOfService.from_row(row) }
    end
    alias to_ary to_a

    def ==(other) = other.respond_to?(:to_ary) && to_a == other.to_ary

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    alias async_count count
    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def exists? = !to_a.empty?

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

    def live
      Collection.new.live
    end

    def upcoming
      Collection.new.upcoming
    end

    def draft
      Collection.new.draft
    end

    def current
      live.first || upcoming.first
    end

    def where(conditions = {})
      published.where(conditions)
    end

    def first = Collection.new.order(id: :asc).limit(1).first

    def find(id)
      row = read { |db| TermsOfServiceQueries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find TermsOfService with 'id'=#{id.inspect}")
    end

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys
      if attrs.keys == [:effective_date]
        row = read { |db| TermsOfServiceQueries::FindByEffectiveDate.call(db, effective_date: attrs[:effective_date]) }
        return row ? from_row(row) : nil
      end
      all.to_a.find { |r| attrs.all? { |k, v| r.public_send(k) == v } }
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find TermsOfService")
    end

    def count
      read { |db| TermsOfServiceQueries::Count.call(db) }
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
    super(attributes || {})
  end

  def new_record? = @new_record == true
  def persisted? = !new_record?
  def destroyed? = @destroyed == true

  def reload(*)
    fresh = self.class.find(id)
    assign_attributes(fresh.attributes)
    @new_record = false
    @destroyed = false
    self
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def published?
    published_at.present?
  end

  def effective?
    published? && effective_date&.past?
  end

  def notification_sent?
    notification_sent_at.present?
  end

  def usable_effective_date
    effective_date || Time.zone.today
  end

  def succeeded_by
    return nil unless published? && effective_date

    row = self.class.read { |db| TermsOfServiceQueries::SucceededBy.call(db, effective_date:, id: id.to_i) }
    row ? self.class.from_row(row) : nil
  end

  def email_notification_cutoff
    published_at - NOTIFICATION_ACTIVITY_CUTOFF
  end

  def require_interstitial!
    return unless published_at

    self.class.write('TermsOfServiceQueries::RequireInterstitial') do |db|
      TermsOfServiceQueries::RequireInterstitial.call(db, published_at:, cutoff: email_notification_cutoff)
    end
  end

  def notification_user_ids
    return [] unless published_at

    self.class.read { |db| TermsOfServiceQueries::Recipients.call(db, published_at:, cutoff: email_notification_cutoff) }
  end

  def scope_for_notification
    User.where(id: notification_user_ids)
  end

  def update_attribute(name, value)
    raise ArgumentError, "Unsupported terms field: #{name}" unless name.to_sym == :effective_date

    row = self.class.write('TermsOfServiceQueries::SetEffectiveDate') do |db|
      TermsOfServiceQueries::SetEffectiveDate.call(db, id:, effective_date: value&.to_date, now: Time.now.utc)
    end
    return false unless row

    self.effective_date = row.effective_date
    self.updated_at = row.updated_at
    true
  end

  def mark_notified!
    row = self.class.write('TermsOfServiceQueries::MarkNotified') do |db|
      TermsOfServiceQueries::MarkNotified.call(db, id:, now: Time.now.utc)
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    self.notification_sent_at = row.notification_sent_at
    self.updated_at = row.updated_at
  end

  def save(validate: true)
    save!(validate:)
    true
  rescue Mastodon::Persistence::RecordInvalid
    false
  end

  def save!(validate: true)
    raise Mastodon::Persistence::RecordInvalid.new(self) if validate && !valid?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        TermsOfServiceQueries::Insert.call(
          db, changelog: changelog.to_s, effective_date:, notification_sent_at:, published_at:,
              text: text.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        TermsOfServiceQueries::Update.call(
          db, id:, changelog: changelog.to_s, effective_date:, notification_sent_at:, published_at:,
              text: text.to_s, updated_at: now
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

    self.class.write(DELETE_LABEL) { |db| TermsOfServiceQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'TermsOfService was not destroyed')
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

  def validate_effective_date_uniqueness
    return if effective_date.blank?

    exists = if new_record?
               self.class.read { |db| TermsOfServiceQueries::ExistsByEffectiveDate.call(db, effective_date:) }
             else
               self.class.read { |db| TermsOfServiceQueries::ExistsByEffectiveDateExcept.call(db, effective_date:, except_id: id.to_i) }
             end
    errors.add(:effective_date, :taken) if exists
  end

  def effective_date_cannot_be_in_the_past
    return if effective_date.blank?

    min_date = TermsOfService.live.pick(:effective_date) || Time.zone.today
    errors.add(:effective_date, :too_soon, date: min_date) if effective_date < min_date
  end
end
