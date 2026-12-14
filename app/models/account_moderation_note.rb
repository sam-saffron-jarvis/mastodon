# frozen_string_literal: true

# == Schema Information
#
# Table name: account_moderation_notes
#
#  id                :bigint(8)        not null, primary key
#  content           :text             not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#

# Plain ActiveModel replacement for the retired AccountModerationNote
# ActiveRecord model. All SQL is in AccountModerationNoteQueries.
class AccountModerationNote
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks
  extend ActiveModel::Naming

  CONTENT_SIZE_LIMIT = 2_000

  INSERT_LABEL = 'AccountModerationNoteQueries::Insert'.freeze
  DELETE_LABEL = 'AccountModerationNoteQueries::Delete'.freeze
  DELETE_FOR_TARGET_ACCOUNTS_LABEL = 'AccountModerationNoteQueries::DeleteForTargetAccounts'.freeze
  REASSIGN_ACCOUNT_LABEL = 'AccountModerationNoteQueries::ReassignAccountId'.freeze
  REASSIGN_TARGET_LABEL = 'AccountModerationNoteQueries::ReassignTargetAccountId'.freeze

  attribute :id, :integer, limit: 8
  attribute :account_id, :integer, limit: 8
  attribute :target_account_id, :integer, limit: 8
  attribute :content, :string
  attribute :created_at, ActiveRecord::Type::DateTime.new
  attribute :updated_at, ActiveRecord::Type::DateTime.new

  validates :content, presence: true, length: { maximum: CONTENT_SIZE_LIMIT }

  class Collection
    include Enumerable

    def initialize(column:, value:)
      @column = column
      @value = value
    end

    def chronological = self
    def latest = self
    def includes(*) = self
    def preload(*) = self
    def references(*) = self
    def reorder(*) = self

    def new(attributes = {})
      attrs = attributes.respond_to?(:to_h) ? attributes.to_h : attributes
      AccountModerationNote.new(attrs.merge(@column => @value))
    end

    def delete_all
      if @column == :target_account_id && @value.is_a?(Array)
        return 0 if @value.empty?

        AccountModerationNote.write(AccountModerationNote::DELETE_FOR_TARGET_ACCOUNTS_LABEL) do |db|
          AccountModerationNoteQueries::DeleteForTargetAccounts.call(db, target_account_ids: @value.map(&:to_i))
        end
      else
        to_a.each(&:destroy!)
      end
    end

    def find_each(&block)
      return enum_for(:find_each) unless block

      to_a.each(&block)
    end

    def count(*args, &block)
      args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    end

    def to_a
      rows = AccountModerationNote.read do |db|
        case [@column, @value.is_a?(Array)]
        when [:account_id, false]
          AccountModerationNoteQueries::ByAccountId.call(db, account_id: @value)
        when [:account_id, true]
          AccountModerationNoteQueries::ByAccountIds.call(db, account_ids: @value.map(&:to_i))
        when [:target_account_id, false]
          AccountModerationNoteQueries::ByTargetAccountId.call(db, target_account_id: @value)
        when [:target_account_id, true]
          AccountModerationNoteQueries::ByTargetAccountIds.call(db, target_account_ids: @value.map(&:to_i))
        else
          raise ArgumentError, "unsupported AccountModerationNote condition #{@column.inspect}"
        end
      end
      rows.map { |row| AccountModerationNote.from_row(row) }
    end
    alias to_ary to_a

    def each(&block)
      return to_a.each unless block

      to_a.each(&block)
    end

    def first(*args) = to_a.first(*args)
    def last(*args) = to_a.last(*args)
    def empty? = to_a.empty?
    def size = to_a.size
    def exists? = !to_a.empty?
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
      Qsql.source.with(connection_owner: self) { |db| yield db }
    end

    def write(label)
      if Mastodon::QsqlRuntime.ar_free?
        Qsql.source.with(connection_owner: self, allowed_writes: [label]) { |db| yield db }
      else
        Qsql.source.with(connection_owner: self) { |db| yield db }
      end
    end

    def where(conditions = {})
      attrs = conditions.to_h.symbolize_keys
      raise ArgumentError, "unsupported AccountModerationNote conditions #{attrs.keys.inspect}" unless attrs.size == 1 && %i[account_id target_account_id].include?(attrs.keys.first)

      key, value = attrs.first
      Collection.new(column: key, value:)
    end

    def find(id)
      row = read { |db| AccountModerationNoteQueries::Find.call(db, id: id) }
      row ? from_row(row) : raise(ActiveRecord::RecordNotFound, "Couldn't find AccountModerationNote with 'id'=#{id.inspect}")
    end

    def count
      read { |db| AccountModerationNoteQueries::Count.call(db) }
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

  def [](attribute)
    @attributes.fetch_value(attribute.to_s)
  end

  def []=(attribute, value)
    _write_attribute(attribute.to_s, value)
  end

  def account
    return @account if defined?(@account) && @account
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def target_account
    return @target_account if defined?(@target_account) && @target_account
    return nil if target_account_id.nil?

    @target_account = Account.find_by(id: target_account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def target_account=(value)
    @target_account = value
    self.target_account_id = value&.id
  end

  def save
    return false unless valid?

    save!
    true
  end

  def save!
    raise ActiveModel::ValidationError, self unless valid?

    now = Time.now.utc
    row = self.class.write(INSERT_LABEL) do |db|
      AccountModerationNoteQueries::Insert.call(
        db, account_id:, target_account_id:, content:, created_at: created_at || now, updated_at: now
      )
    end
    self.id = row.id
    self.created_at = row.created_at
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
    update(attributes, **keywords) || raise(ActiveModel::ValidationError, self)
  end

  def update_attribute(attribute, value)
    name = attribute.to_sym
    now = Time.now.utc
    label, query, bind = case name
                         when :account_id
                           [REASSIGN_ACCOUNT_LABEL, AccountModerationNoteQueries::ReassignAccountId, :value]
                         when :target_account_id
                           [REASSIGN_TARGET_LABEL, AccountModerationNoteQueries::ReassignTargetAccountId, :value]
                         else
                           raise ArgumentError, "unsupported AccountModerationNote attribute #{name.inspect}"
                         end
    self.class.write(label) { |db| query.call(db, id:, bind => value, updated_at: now) }
    write_attribute(attribute, value)
    self.updated_at = now
    true
  end

  def write_attribute(attribute, value)
    self[attribute] = value
  end

  def destroy
    return if new_record? || @destroyed

    self.class.write(DELETE_LABEL) { |db| AccountModerationNoteQueries::Delete.call(db, id:) }
    @destroyed = true
    self
  end

  def destroy!
    destroy || raise(ActiveRecord::RecordNotDestroyed, 'AccountModerationNote was not destroyed')
  end

  private

  def mark_persisted!
    @new_record = false
  end
end
