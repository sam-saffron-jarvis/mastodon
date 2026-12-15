# frozen_string_literal: true

class AccountModerationNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include PlainModelAssociations

  CONTENT_SIZE_LIMIT = 2_000
  COLUMN_NAMES = %w(id content created_at updated_at account_id target_account_id).freeze

  attribute :id, :integer, limit: 8
  attribute :content, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8

  class Collection
    include Enumerable

    def initialize(notes)
      @notes = notes
    end

    def each(&block) = @notes.each(&block)
    def chronological = @notes.sort_by(&:id)
  end

  class << self
    def table_name = 'account_moderation_notes'
    def i18n_scope = :activerecord
    def model_name = @model_name ||= ActiveModel::Name.new(self, nil, 'AccountModerationNote')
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
      Account.translate_errors { Qsql.source.with(connection_owner: AccountModerationNote, &block) }
    end

    def write(&block)
      Account.translate_errors { Qsql.source.with(connection_owner: AccountModerationNote, &block) }
    end

    def count = read { |db| AccountModerationNoteQueries::Count.call(db) }

    def find(id)
      row = read { |db| AccountModerationNoteQueries::Find.call(db, id: id.to_i) }
      return instantiate(row.to_h) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountModerationNote with 'id'=#{id.inspect}"
    end

    def where(ownership)
      notes = case ownership.keys
              when [:account_id] then authored_by(ownership.fetch(:account_id))
              when [:target_account_id] then about_account(ownership.fetch(:target_account_id))
              else raise ArgumentError, 'Specify one account for moderation notes'
              end
      Collection.new(notes)
    end

    def authored_by(account_id)
      read { |db| AccountModerationNoteQueries::ByAccountId.call(db, account_id:) }
        .map { |row| instantiate(row.to_h) }
    end

    def about_account(target_account_id)
      read { |db| AccountModerationNoteQueries::ByTargetAccountId.call(db, target_account_id:) }
        .map { |row| instantiate(row.to_h) }
    end

    def for_account_review(target_account_id)
      read { |db| AccountModerationNoteQueries::ForReview.call(db, target_account_id:) }.map do |row|
        instantiate(row.note).preload_author(Account.instantiate(row.author))
      end
    end

    def delete_about_accounts(target_account_ids)
      return if target_account_ids.empty?

      write { |db| AccountModerationNoteQueries::DeleteForTargetAccounts.call(db, target_account_ids:) }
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

  validates :content, presence: true, length: { maximum: CONTENT_SIZE_LIMIT }

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super()
    @original_attributes = current_attributes
    assign_attributes(attributes) if attributes
  end

  def init_from_row(attributes)
    initialize(attributes.slice(*COLUMN_NAMES))
    @new_record = false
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
  def new_record? = @new_record
  def persisted? = !(@new_record || @destroyed)
  def destroyed? = @destroyed
  def readonly? = false
  def strict_loading? = false
  def marked_for_destruction? = false
  def changed? = true
  def has_changes_to_save? = changed?

  def ==(other)
    other.instance_of?(self.class) && !id.nil? && other.id == id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  def preload_author(record)
    @author = record
    self
  end

  def account
    return @author if defined?(@author) && @author&.id == account_id

    assigned = assigned_association(:account)
    return assigned if assigned && assigned.id == account_id

    Account.find_by(id: account_id) if account_id
  end

  def target_account
    assigned = assigned_association(:target_account)
    return assigned if assigned && assigned.id == target_account_id

    Account.find_by(id: target_account_id) if target_account_id
  end

  def account=(value)
    remember_association(:account, value)
    self.account_id = value&.id
  end
  def target_account=(value)
    remember_association(:target_account, value)
    self.target_account_id = value&.id
  end

  def save(**options)
    return false unless options[:validate] == false || valid?(new_record? ? :create : :update)

    persist_assigned_association(:account, :account_id)
    persist_assigned_association(:target_account, :target_account_id)

    if @new_record
      self.created_at ||= Time.current.floor(6)
      self.updated_at ||= Time.current.floor(6)
      binds = attributes.symbolize_keys
      row = self.class.write do |db|
        id.present? ? AccountModerationNoteQueries::InsertWithId.call(db, **binds) : AccountModerationNoteQueries::Insert.call(db, **binds.except(:id))
      end
      self.id = row.id
      self.created_at = row.created_at
      self.updated_at = row.updated_at
      @new_record = false
    else
      self.updated_at = Time.current.floor(6)
      row = self.class.write { |db| AccountModerationNoteQueries::UpdateAll.call(db, **attributes.symbolize_keys.except(:created_at)) }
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

  def destroy
    self.class.write { |db| AccountModerationNoteQueries::Delete.call(db, id: id) }
    @destroyed = true
    true
  end
  alias destroy! destroy
end
