# frozen_string_literal: true

# == Schema Information
#
# Table name: username_blocks
#
#  id                  :bigint(8)        not null, primary key
#  allow_with_approval :boolean          default(FALSE), not null
#  exact               :boolean          default(FALSE), not null
#  normalized_username :string           not null
#  username            :string           not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#
# Plain ActiveModel replacement for the retired UsernameBlock ActiveRecord
# model. All SQL is in UsernameBlockQueries.
class UsernameBlock
  include ActiveModel::Model
  include ActiveModel::Attributes
  extend ActiveModel::Naming

  HOMOGLYPHS = {
    '1' => 'i',
    '2' => 'z',
    '3' => 'e',
    '4' => 'a',
    '5' => 's',
    '7' => 't',
    '8' => 'b',
    '9' => 'g',
    '0' => 'o',
  }.freeze
  HOMOGLYPH_PATTERN = Regexp.union(HOMOGLYPHS.keys)

  INSERT_LABEL = 'UsernameBlockQueries::Insert'.freeze
  UPDATE_LABEL = 'UsernameBlockQueries::Update'.freeze
  DELETE_LABEL = 'UsernameBlockQueries::Delete'.freeze

  attribute :id, :integer, limit: 8
  attribute :allow_with_approval, :boolean, default: false
  attribute :exact, :boolean, default: false
  attribute :normalized_username, :string
  attribute :username, :string
  attribute :created_at, ActiveModel::Type::DateTime.new
  attribute :updated_at, ActiveModel::Type::DateTime.new

  validates :username, presence: true
  validate :validate_username_uniqueness

  def self.normalize_username(value)
    value.to_s.downcase.gsub(HOMOGLYPH_PATTERN, HOMOGLYPHS)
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

    def alphabetical_page(page:, limit: Kaminari.config.default_per_page)
      offset = ([page.to_i, 1].max - 1) * limit
      total, rows = read do |db|
        count = UsernameBlockQueries::Count.call(db)
        records = offset < count ? UsernameBlockQueries::AlphabeticalPage.call(db, limit:, offset:) : []
        [count, records]
      end
      Kaminari.paginate_array(rows.map { |row| from_row(row) }, total_count: total, limit:, offset:)
    end

    def selected(ids)
      ids = Array(ids).map(&:to_i)
      return [] if ids.empty?

      read { |db| UsernameBlockQueries::ByIds.call(db, ids:) }.map { |row| from_row(row) }
    end

    def find(id)
      row = read { |db| UsernameBlockQueries::Find.call(db, id: id) }
      row ? from_row(row) : raise(Mastodon::Persistence::RecordNotFound, "Couldn't find UsernameBlock with 'id'=#{id.inspect}")
    end

    def find_by(username:)
      row = read { |db| UsernameBlockQueries::FindByUsername.call(db, username:) }
      from_row(row) if row
    end

    def count
      read { |db| UsernameBlockQueries::Count.call(db) }
    end

    def matches?(str, allow_with_approval: false)
      normalized = normalize_username(str)
      read do |db|
        !UsernameBlockQueries::MatchesExact.call(db, normalized_username: normalized, allow_with_approval: allow_with_approval).nil? ||
          !UsernameBlockQueries::MatchesPartial.call(db, normalized_username: normalized, allow_with_approval: allow_with_approval).nil?
      end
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

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def exact? = exact == true
  def allow_with_approval? = allow_with_approval == true

  def comparison
    exact? ? 'equals' : 'contains'
  end

  def comparison=(value)
    self.exact = value.to_s == 'equals'
  end

  def username=(value)
    self[:username] = value
    self.normalized_username = self.class.normalize_username(value)
  end

  def normalized_username=(value)
    self[:normalized_username] = value.nil? ? nil : self.class.normalize_username(value)
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    self.normalized_username = username
    raise Mastodon::Persistence::RecordInvalid.new(self) unless valid?

    now = Time.now.utc
    if new_record?
      row = self.class.write(INSERT_LABEL) do |db|
        UsernameBlockQueries::Insert.call(
          db, allow_with_approval: allow_with_approval? ? true : false, exact: exact? ? true : false,
              normalized_username:, username: username.to_s, created_at: now, updated_at: now
        )
      end
      self.id = row.id
      self.created_at = row.created_at
    else
      row = self.class.write(UPDATE_LABEL) do |db|
        UsernameBlockQueries::Update.call(
          db, id:, allow_with_approval: allow_with_approval? ? true : false, exact: exact? ? true : false,
              normalized_username:, username: username.to_s, updated_at: now
        )
      end
    end
    self.updated_at = row.updated_at
    @new_record = false
    self
  end

  def update(attributes = {})
    assign_attributes(attributes)
    save
  end

  def update!(attributes = {})
    update(attributes) || raise(ActiveModel::ValidationError, self)
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| UsernameBlockQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(Mastodon::Persistence::RecordNotDestroyed, 'UsernameBlock was not destroyed')
  end

  def to_log_human_identifier
    username
  end

  def to_param
    id&.to_s
  end

  private

  def mark_persisted!
    @new_record = false
  end

  def validate_username_uniqueness
    return if username.blank?

    exists = if new_record?
               self.class.read { |db| UsernameBlockQueries::ExistsByUsername.call(db, username:) }
             else
               self.class.read { |db| UsernameBlockQueries::ExistsByUsernameExcept.call(db, username:, id:) }
             end
    errors.add(:username, :taken) if exists
  end
end
