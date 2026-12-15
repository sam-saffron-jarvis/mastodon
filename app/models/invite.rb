# frozen_string_literal: true

class Invite
  extend PlainModelTransaction
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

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

  class Collection
    include Enumerable
    attr_reader :conditions

    def initialize(rows, conditions = {})
      @rows = rows
      @conditions = conditions
    end

    def each(&b) = @rows.each(&b)
    def to_a = @rows
    alias to_ary to_a
    def empty? = @rows.empty?
    def any?(*a, &b) = @rows.any?(*a, &b)
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count
      return @rows.size unless @conditions.keys == [:user_id]

      Invite.read { |db| InviteQueries::CountByUser.call(db, user_id: @conditions[:user_id]) }
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect
    def order(ordering)
      raise ArgumentError, 'unsupported invite ordering' unless ordering == { id: :desc }

      self.class.new(@rows.sort_by(&:id).reverse, @conditions)
    end

    def find(id)
      @rows.find { |row| row.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Invite")
    end
  end

  class << self
    def table_name = 'invites'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'Invite')
    def column_names = COLUMN_NAMES
    def ignored_columns = []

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

    def count = read { |db| InviteQueries::AdminCount.call(db) }

    def exists?(conditions)
      return read { |db| InviteQueries::Unbounded.call(db) } if conditions == { expires_at: nil }

      where(conditions).any?
    end

    def expire_available!
      write { |db| InviteQueries::ExpireAvailable.call(db, now: Time.now.utc) }
    end

    def find(id)
      row = read { |db| InviteQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.attributes) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find Invite with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      attrs = attributes.transform_keys(&:to_sym)
      row = if attrs.keys == [:id]
              attrs[:id] && read { |db| InviteQueries::Find.call(db, id: attrs[:id].to_i) }
            elsif attrs.keys == [:code]
              read { |db| InviteQueries::FindByCode.call(db, code: attrs[:code]) }
            end
      return row && instantiate(row.attributes) if row
      where(attrs).first
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, 'Couldn\'t find Invite')
    end

    def where(conditions = nil)
      conditions = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      conditions.each do |key, value|
        case key
        when :user_id, :code, :id
          parts << key
          binds[key] = value
        when :user
          parts << :user_id
          binds[:user_id] = value.respond_to?(:id) ? value.id : value.to_i
        else
          raise NotImplementedError, "unsupported Invite filter #{key}"
        end
      end
      rows = parts.empty? ? read { |db| InviteQueries::Collection.call(db) } : read { |db| InviteQueries::Collection.variant(*parts).call(db, **binds) }
      Collection.new(rows.map { |row| instantiate(row.attributes) }, conditions)
    end

    def available
      rows = read { |db| InviteQueries::Collection.variant(:available).call(db, now: Time.now.utc) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def expired
      rows = read { |db| InviteQueries::Collection.variant(:expired).call(db, now: Time.now.utc) }
      Collection.new(rows.map { |row| instantiate(row.attributes) })
    end

    def create(attributes = nil)
      record = new(attributes)
      record.save
      record
    end

    def create!(attributes = nil)
      record = new(attributes)
      record.save!
      record
    end
  end

  validates :comment, length: { maximum: COMMENT_SIZE_LIMIT }
  validates :user, presence: { message: :required }

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize
    @new_record = false
    attributes.each { |k, v| self[k] = v if COLUMN_NAMES.include?(k) }
    @original_attributes = current_attributes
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
  def changes
    baseline = @original_attributes || {}
    current_attributes.each_with_object({}) { |(k, v), out| out[k] = [baseline[k], v] unless baseline[k] == v }
  end
  def changed? = changes.any?
  def read_attribute_for_serialization(name)
    public_send(name)
  end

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
  def has_changes_to_save? = changed?

  def set_code
    loop do
      self.code = VALID_CODE_CHARACTERS.sample(8).join
      break if Invite.find_by(code: code).nil?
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
    @original_attributes.merge!('expires_at' => expires_at, 'updated_at' => updated_at)
    true
  end

  def reload
    row = self.class.read { |db| InviteQueries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find Invite with 'id'=#{id.inspect}" unless row

    init_from_row(row.attributes.to_h.transform_keys(&:to_s))
    errors.clear
    self
  end

  def user
    assigned_association(:user) || User.find_by(id: user_id)
  end

  def user=(record)
    remember_association(:user, record)
    self.user_id = record&.id
  end

  def save(**options)
    persist_assigned_association(:user, :user_id)
    set_code if new_record? && code.blank?
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    if @new_record
      self.uses ||= 0
      self.autofollow = false if autofollow.nil?
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? InviteQueries::InsertWithId.call(db, **binds) : InviteQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| InviteQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at).merge(id: id, updated_at: updated_at)) }
      self.updated_at = row&.updated_at || updated_at
    end
    @original_attributes = current_attributes
    true
  end

  def save!(**options)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**options)

    true
  end

  def update(attrs = {})
    assign_attributes(attrs)
    save
  end

  def update!(attrs = {})
    assign_attributes(attrs)
    save!
  end

  def increment!(name, by = 1)
    if name.to_sym == :uses && persisted?
      self.uses = (uses || 0) + by
      result = self.class.write { |db| InviteQueries::IncrementUses.call(db, id: id) }
      @original_attributes = current_attributes
      result
    else
      public_send(:"#{name}=", public_send(name).to_i + by)
      save!
    end
  end

  def destroy
    self.class.write { |db| InviteQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
end


class Invite
  def self.reflect_on_association(name)
    case name.to_sym
    when :user
      User::AssociationReflection.new(
        name: :user,
        macro: :belongs_to,
        options: { class_name: 'User', inverse_of: :invites, active_record: self, required: true, optional: false }
      )
    when :users
      User::AssociationReflection.new(
        name: :users,
        macro: :has_many,
        options: { class_name: 'User', inverse_of: :invite, active_record: self }
      )
    end
  end
end
