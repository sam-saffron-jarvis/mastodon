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

  INSERT_LABEL = 'InstanceTerms::Queries::Insert'.freeze
  UPDATE_LABEL = 'InstanceTerms::Queries::UpdateDraft'.freeze
  DELETE_LABEL = 'InstanceTerms::Queries::Delete'.freeze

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

    def published = read { |db| InstanceTerms::Queries::Published.call(db) }.map { |row| from_row(row) }
    def live = read { |db| InstanceTerms::Queries::Live.call(db) }.map { |row| from_row(row) }
    def upcoming = read { |db| InstanceTerms::Queries::Upcoming.call(db) }.map { |row| from_row(row) }
    def draft = read { |db| InstanceTerms::Queries::Drafts.call(db) }.map { |row| from_row(row) }

    def latest_published
      row = read { |db| InstanceTerms::Queries::LatestPublished.call(db) }
      from_row(row) if row
    end

    def latest_draft
      row = read { |db| InstanceTerms::Queries::LatestDraft.call(db) }
      from_row(row) if row
    end

    def latest_live
      row = read { |db| InstanceTerms::Queries::LatestLive.call(db) }
      from_row(row) if row
    end

    def current
      row = read { |db| InstanceTerms::Queries::LatestLive.call(db) || InstanceTerms::Queries::NextUpcoming.call(db) }
      from_row(row) if row
    end

    def published_on!(date)
      effective_date = Date.iso8601(date.to_s)
      row = read { |db| InstanceTerms::Queries::FindByEffectiveDate.call(db, effective_date:) }
      raise Mastodon::Persistence::RecordNotFound unless row

      from_row(row)
    rescue Date::Error
      raise Mastodon::Persistence::RecordNotFound
    end

    def find(id)
      row = read { |db| InstanceTerms::Queries::Find.call(db, id:) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find TermsOfService with 'id'=#{id.inspect}")
    end

    def count
      read { |db| InstanceTerms::Queries::Count.call(db) }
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

    row = self.class.read { |db| InstanceTerms::Queries::SucceededBy.call(db, effective_date:, id: id.to_i) }
    row ? self.class.from_row(row) : nil
  end

  def email_notification_cutoff
    published_at - NOTIFICATION_ACTIVITY_CUTOFF
  end

  def require_interstitial!
    return unless published_at

    self.class.write('InstanceTerms::Queries::RequireInterstitial') do |db|
      InstanceTerms::Queries::RequireInterstitial.call(db, published_at:, cutoff: email_notification_cutoff)
    end
  end

  def set_effective_date!(value)
    row = self.class.write('InstanceTerms::Queries::SetEffectiveDate') do |db|
      InstanceTerms::Queries::SetEffectiveDate.call(db, id:, effective_date: value&.to_date, now: Time.now.utc)
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    self.effective_date = row.effective_date
    self.updated_at = row.updated_at
    true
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
        InstanceTerms::Queries::Insert.call(
          db, changelog: changelog.to_s, effective_date:, notification_sent_at:, published_at:,
              text: text.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        InstanceTerms::Queries::UpdateDraft.call(
          db, id:, changelog: changelog.to_s, effective_date:, published_at:,
              text: text.to_s, updated_at: now
        )
      end
      raise Mastodon::Persistence::RecordNotFound unless row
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

    self.class.write(DELETE_LABEL) { |db| InstanceTerms::Queries::Delete.call(db, id:) }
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
               self.class.read { |db| InstanceTerms::Queries::ExistsByEffectiveDate.call(db, effective_date:) }
             else
               self.class.read { |db| InstanceTerms::Queries::ExistsByEffectiveDateExcept.call(db, effective_date:, except_id: id.to_i) }
             end
    errors.add(:effective_date, :taken) if exists
  end

  def effective_date_cannot_be_in_the_past
    return if effective_date.blank?

    min_date = TermsOfService.latest_live&.effective_date || Time.zone.today
    errors.add(:effective_date, :too_soon, date: min_date) if effective_date < min_date
  end
end
