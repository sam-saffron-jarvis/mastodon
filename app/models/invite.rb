# frozen_string_literal: true

class Invite
  include ActiveModel::Model
  include ActiveModel::Attributes

  COMMENT_SIZE_LIMIT = 420
  ELIGIBLE_CODE_CHARACTERS = [*('a'..'z'), *('A'..'Z'), *('0'..'9')].freeze
  EXPIRATION_DURATIONS = [30.minutes, 1.hour, 6.hours, 12.hours, 1.day, 1.week].freeze
  HOMOGLYPHS = %w(0 1 I l O).freeze
  MAX_USES_COUNTS = [1, 5, 10, 25, 50, 100].freeze
  VALID_CODE_CHARACTERS = (ELIGIBLE_CODE_CHARACTERS - HOMOGLYPHS).freeze
  COLUMN_NAMES = %w(id autofollow code comment expires_at max_uses uses created_at updated_at user_id).freeze

  attribute :id, :integer, limit: 8
  attribute :autofollow, :boolean, default: false
  attribute :code, :string, default: ''
  attribute :comment, :string
  attribute :expires_at, :datetime
  attribute :max_uses, :integer
  attribute :uses, :integer, default: 0
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :user_id, :integer, limit: 8

  class << self
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Invite')
    def instantiate(attributes)
      return if attributes.nil?

      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      new(attrs.stringify_keys.slice(*COLUMN_NAMES))
    end

    def read(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def count = read { |db| InviteQueries::AdminCount.call(db) }

    def without_expiration?
      read { |db| InviteQueries::Unbounded.call(db) }
    end

    def expire_available!
      write { |db| InviteQueries::ExpireAvailable.call(db, now: Time.now.utc) }
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Invite with 'id'=#{id.inspect}")
    end

    def lookup(id)
      row = read { |db| InviteQueries::Find.call(db, id: id.to_i) }
      instantiate(row&.attributes)
    end

    def lookup_code(code)
      row = read { |db| InviteQueries::FindByCode.call(db, code:) }
      instantiate(row&.attributes)
    end

    def find_code!(code)
      lookup_code(code) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Invite")
    end

    def for_owner(user_id)
      read { |db| InviteQueries::ByUser.call(db, user_id:) }.map { |row| instantiate(row.attributes) }
    end

    def count_for_owner(user_id)
      read { |db| InviteQueries::CountByUser.call(db, user_id:) }
    end

    def find_owned!(user_id, id)
      row = read { |db| InviteQueries::FindOwned.call(db, user_id:, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Invite"
    end

    # Generates the code and inserts an invite owned by a persisted user.
    def create_for_user(user, attributes = {})
      record = new(attributes)
      raise ArgumentError, 'invite IDs are assigned on creation' if record.id

      record.user = user
      if user && !user.persisted?
        raise Mastodon::Persistence::RecordInvalid, user unless user.save

        record.user_id = user.id
      end

      record.set_code if record.code.blank?
      return record unless record.valid?(:create)

      record.uses ||= 0
      record.autofollow = false if record.autofollow.nil?
      record.created_at ||= Time.current.floor(6)
      record.updated_at ||= Time.current.floor(6)
      row = write { |db| InviteQueries::Insert.call(db, **record.attributes.symbolize_keys.except(:id)) }
      record.id = row.id
      record.created_at = row.created_at
      record.updated_at = row.updated_at
      record
    end
  end

  validates :comment, length: { maximum: COMMENT_SIZE_LIMIT }
  validates :user, presence: { message: :required }

  def new_record? = id.nil?
  def persisted? = id.present?

  def ==(other)
    return true if equal?(other)

    other.is_a?(Invite) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    id.nil? ? object_id.hash : [Invite, id].hash
  end

  def set_code
    loop do
      self.code = VALID_CODE_CHARACTERS.sample(8).join
      break unless self.class.read { |db| InviteQueries::ExistsCode.call(db, code:) }
    end
  end

  def valid_for_use?
    (max_uses.nil? || uses < max_uses) && !expired? && user&.functional?
  end

  def bypass_approval?
    user&.role&.can?(:invite_bypass_approval)
  end

  def autofollow? = !!autofollow

  def expires?
    !expires_at.nil?
  end

  def expired?
    expires? && expires_at < Time.now.utc
  end

  def expires_in
    return @expires_in if defined?(@expires_in)

    expires_at.nil? ? nil : (expires_at - created_at).to_i
  end

  def expires_in=(interval)
    self.expires_at = interval.present? ? interval.to_i.seconds.from_now : nil
    @expires_in = interval
  end

  def expire!
    row = self.class.write { |db| InviteQueries::Expire.call(db, id:, now: Time.now.utc) }
    raise Mastodon::Persistence::RecordNotFound unless row

    self.expires_at = row.expires_at
    self.updated_at = row.updated_at
    true
  end

  def user
    @user || (User.find_by(id: user_id) if user_id)
  end

  def user=(record)
    @user = record
    self.user_id = record&.id
  end
end
