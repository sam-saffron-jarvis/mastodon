# frozen_string_literal: true

class LoginActivity
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  COLUMN_NAMES = %w(id authentication_method failure_reason ip provider success user_agent created_at user_id).freeze
  METHODS = %w(password otp webauthn sign_in_token omniauth).freeze

  attribute :id, :integer, limit: 8
  attribute :authentication_method, :string
  attribute :failure_reason, :string
  attribute :ip, :string
  attribute :provider, :string
  attribute :success, :boolean
  attribute :user_agent, :string
  attribute :created_at, :datetime
  attribute :user_id, :integer, limit: 8

  # A live count, not a loadable relationship. Older callers of
  # User#login_activities still count an outcome before and after an attempt.
  OutcomeCounts = Data.define(:user_id, :success) do
    def where(success:) = with(success:)

    def count
      LoginActivity.count_for_user(user_id, success:)
    end
  end

  class << self
    def table_name = 'login_activities'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'LoginActivity')
    def column_names = COLUMN_NAMES
    def ignored_columns = []
    def authentication_methods = METHODS.index_by(&:itself)

    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      record = allocate
      record.send(:init_from_row, attrs.transform_keys(&:to_s))
      record
    end

    def read(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def record_attempt(user_id:, authentication_method:, success:, ip:, user_agent:, provider: nil, failure_reason: nil)
      new(user_id:, authentication_method:, success:, ip:, user_agent:, provider:, failure_reason:).tap(&:save)
    end

    def recent_page_for(user_id, page:, limit: Kaminari.config.default_per_page)
      offset = ([page.to_i, 1].max - 1) * limit
      total, rows = read do |db|
        count = LoginActivityQueries::CountForUser.call(db, user_id:)
        page_rows = offset < count ? LoginActivityQueries::RecentPageForUser.call(db, user_id:, limit:, offset:) : []
        [count, page_rows]
      end
      entries = rows.map { |row| instantiate(row.attributes) }
      Kaminari.paginate_array(entries, total_count: total, limit:, offset:)
    end

    def count
      read { |db| LoginActivityQueries::Count.call(db) }
    end

    def count_for_user(user_id, success: :any)
      return 0 unless user_id

      read do |db|
        if success == :any
          LoginActivityQueries::CountForUser.call(db, user_id:)
        else
          LoginActivityQueries::CountForUserByOutcome.call(db, user_id:, success:)
        end
      end
    end

    def delete_for_user(user_id)
      write { |db| LoginActivityQueries::DeleteByUser.call(db, user_id:) }
    end

    def delete_expired(before:)
      max_id = (2**63) - 1
      loop do
        ids = write do |db|
          batch = LoginActivityQueries::ExpiredBatch.call(db, cutoff: before, max_id:).map(&:id)
          LoginActivityQueries::DeleteByIds.call(db, ids: batch, cutoff: before) if batch.any?
          batch
        end
        break if ids.empty?

        max_id = ids.last - 1
      end
    end
  end

  validates :authentication_method, inclusion: { in: METHODS }
  validates :user_id, presence: true

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    self
  end
  private :init_from_row

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    @attributes.write_from_user(attribute.to_s, value)
  end
  def current_attributes = COLUMN_NAMES.index_with { |n| self[n] }
  def attributes = current_attributes
  def has_attribute?(name) = COLUMN_NAMES.include?(name.to_s)
  def read_attribute_for_serialization(name)
    public_send(name)
  end

  def success? = !!success

  METHODS.each do |name|
    define_method(:"#{name}?") { authentication_method == name }
  end

  def detection
    @detection = Browser.new(user_agent.to_s) if !defined?(@detection) || @detected_user_agent != user_agent
    @detected_user_agent = user_agent
    @detection
  end

  def browser = detection.id
  def platform = detection.platform.id

  def new_record? = @new_record

  def ==(other)
    return true if equal?(other)

    other.instance_of?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [self.class, id].hash
  end
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false

  def save(**options)
    raise ArgumentError, 'Login activities are append-only' unless new_record?

    persist_assigned_association(:user, :user_id)
    return false unless options[:validate] == false || valid?(:create)

    self.created_at ||= Time.current.floor(6)
    self.user_agent ||= ''
    binds = attributes.symbolize_keys
    row = self.class.write do |db|
      id.present? ? LoginActivityQueries::InsertWithId.call(db, **binds) : LoginActivityQueries::Insert.call(db, **binds.except(:id))
    end
    self.id = row.id
    self.created_at = row.created_at
    @new_record = false
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def reload
    row = self.class.read { |db| LoginActivityQueries::Find.call(db, id: id.to_i) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find LoginActivity with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    self
  end

  def user
    assigned_association(:user) || User.find_by(id: user_id)
  end
  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end
  def destroy
    self.class.write { |db| LoginActivityQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end
