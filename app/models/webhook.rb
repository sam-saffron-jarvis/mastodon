# frozen_string_literal: true

# == Schema Information
#
# Table name: webhooks
#
#  id         :bigint(8)        not null, primary key
#  enabled    :boolean          default(TRUE), not null
#  events     :string           default([]), not null, is an Array
#  secret     :string           default(""), not null
#  template   :text
#  url        :string           not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#

# Replacement for the retired Webhook ActiveRecord model. Reads and writes are
# named statements in WebhookQueries.
class Webhook
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Attributes::Normalization
  include ActiveModel::Validations::Callbacks

  class StringArrayType < ActiveModel::Type::Value
    def type = :string

    def cast(value)
      value.nil? ? [] : Array(value).map(&:to_s)
    end

    def serialize(value)
      cast(value)
    end
  end

  EVENTS = %w(
    account.approved
    account.created
    account.updated
    report.created
    report.updated
    status.created
    status.updated
  ).freeze

  SECRET_LENGTH_MIN = 12
  SECRET_SIZE = 20
  DEFAULT_PER_PAGE = 40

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
  attribute :enabled, :boolean, default: true
  attribute :events, StringArrayType.new, default: []
  attribute :secret, :string, default: ''
  attribute :template, :string
  attribute :url, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime

  attr_writer :current_account

  validates :url, presence: true, url: true
  validates :secret, presence: true, length: { minimum: SECRET_LENGTH_MIN }
  validates :events, presence: true

  validate :events_validation_error, if: :invalid_events?
  validate :validate_permissions
  validate :validate_template

  normalizes :events, with: ->(events) { Array(events).filter_map { |event| event.to_s.strip.presence } }
  before_validation :generate_secret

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

    def find(id)
      raw = id.respond_to?(:id) ? id.id : id
      cast_id = ID_TYPE.cast(raw)
      row = if cast_id && ID_RANGE.cover?(cast_id)
              read { |db| WebhookQueries::Find.call(db, id: cast_id) }
            end
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Webhook with 'id'=#{raw.inspect}"
    rescue ActiveModel::RangeError
      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Webhook with 'id'=#{raw.inspect}"
    end

    # Admin::WebhooksController#index: `Webhook.page(params[:page])` with the
    # configured Kaminari default of 40 per page.
    def page(page = 1, per: DEFAULT_PER_PAGE)
      current = page.respond_to?(:to_i) ? page.to_i : 1
      current = 1 if current < 1
      offset = (current - 1) * per
      rows, total = read do |db|
        [
          WebhookQueries::Page.call(db, limit: per, offset: offset),
          WebhookQueries::Count.call(db),
        ]
      end
      records = rows.map { |row| from_row(row) }
      Kaminari.paginate_array(records, total_count: total, limit: per, offset: offset)
    end

    # WebhookService#webhooks_for_event.
    def enabled_ids_for(event)
      read { |db| WebhookQueries::EnabledIdsForEvent.call(db, event: event.to_s) }
    end

    def enabled
      Collection.new { all.select(&:enabled?) }
    end

    def all
      records = read do |db|
        rows = WebhookQueries::Page.call(db, limit: 2**31 - 1, offset: 0)
        rows.map { |row| from_row(row) }
      end
      Collection.new { records }
    end

    def count
      read { |db| WebhookQueries::Count.call(db) }
    end

    def from_row(row)
      record = new(
        id: row.id,
        enabled: row.enabled,
        events: row.events,
        secret: row.secret,
        template: row.template,
        url: row.url,
        created_at: row.created_at,
        updated_at: row.updated_at
      )
      record.send(:mark_persisted)
      record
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

    def initialize(&loader)
      @loader = loader
    end

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def to_a
      @to_a ||= @loader.call
    end
    alias to_ary to_a

    def empty? = to_a.empty?
    def size = to_a.size
    alias length size
    def first(*) = to_a.first(*)
    def last(*) = to_a.last(*)
    def [](index) = to_a[index]

    def ==(other)
      to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    end
    alias eql? ==

    def hash = to_a.hash
    def inspect = to_a.inspect
  end

  def rotate_secret!
    update!(secret: random_secret)
  end

  def enable!
    update!(enabled: true)
  end

  def disable!
    update!(enabled: false)
  end

  def required_permissions
    events.map { |event| Webhook.permission_for_event(event) }.uniq
  end

  def self.permission_for_event(event)
    case event
    when 'account.approved', 'account.created', 'account.updated'
      :manage_users
    when 'report.created', 'report.updated'
      :manage_reports
    when 'status.created', 'status.updated'
      :view_devops
    end
  end

  def save(validate: true)
    return false if validate && !valid?

    persisted? ? update_record : insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    assign_attributes(attributes)
    save!
    true
  end

  def destroy!
    if persisted?
      self.class.transaction { |db| WebhookQueries::Delete.call(db, id: id) }
    end
    @destroyed = true
    @new_record = false
    self
  end

  def destroy
    destroy!
  end

  def reload
    row = self.class.read { |db| WebhookQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Webhook with 'id'=#{id.inspect}" unless row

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

  def enabled?
    !!enabled
  end

  def to_param
    id&.to_s
  end

  def has_attribute?(name) # rubocop:disable Naming/PredicatePrefix
    self.class.attribute_types.key?(name.to_s)
  end

  def type_for_attribute(name)
    self.class.type_for_attribute(name.to_s)
  end

  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def events_validation_error
    errors.add(:events, :invalid)
  end

  def invalid_events?
    events.blank? || (events - EVENTS).any?
  end

  def validate_permissions
    errors.add(:events, :invalid_permissions) if defined?(@current_account) && required_permissions.any? { |permission| !@current_account.user_role.can?(permission) }
  end

  def validate_template
    return if template.blank?

    begin
      parser = Webhooks::PayloadRenderer::TemplateParser.new
      parser.parse(template)
    rescue Parslet::ParseFailed
      errors.add(:template, :invalid)
    end
  end

  def generate_secret
    self.secret = random_secret if secret.blank?
  end

  def random_secret
    SecureRandom.hex(SECRET_SIZE)
  end

  def assign_row(row)
    self.id = row.id
    self.enabled = row.enabled
    self.events = row.events
    self.secret = row.secret
    self.template = row.template
    self.url = row.url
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
    row = self.class.transaction do |db|
      WebhookQueries::Insert.call(
        db,
        enabled: enabled,
        events: events,
        secret: secret,
        template: template,
        url: url,
        created_at: created_at&.floor(6),
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    @new_record = false
    @destroyed = false
    true
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.transaction do |db|
      WebhookQueries::Update.call(
        db,
        id: id,
        enabled: enabled,
        events: events,
        secret: secret,
        template: template,
        url: url,
        updated_at: updated_at&.floor(6)
      )
    end
    assign_row(row)
    true
  end
end
