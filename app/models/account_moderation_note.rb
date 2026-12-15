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
    attr_reader :conditions
    def initialize(rows, conditions = {})
      @rows = rows
      @conditions = conditions
    end
    def each(&b) = @rows.each(&b)
    def to_a = @rows
    alias to_ary to_a
    def ==(other) = other.respond_to?(:to_ary) && @rows == other.to_ary
    def empty? = @rows.empty?
    def any?(*a, &b) = @rows.any?(*a, &b)
    def first = @rows.first
    def last = @rows.last
    def size = @rows.size
    alias length size
    def count = @rows.size
    def find_each(&b) = @rows.each(&b)
    def includes(*) = self
    def reorder(*) = self
    def order(*) = self
    def chronological = self.class.new(@rows.sort_by(&:id), conditions)
    def select(*) = self
    def limit(*) = self
    def pluck(*cols) = @rows.map { |r| cols.size == 1 ? r.public_send(cols.first) : cols.map { |c| r.public_send(c) } }
    def find(id)
      @rows.find { |r| r.id == id.to_i } || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find AccountModerationNote with 'id'=#{id.inspect}")
    end
    def destroy_all
      @rows.each(&:destroy)
      0
    end
    def delete_all
      @rows.each(&:destroy)
      0
    end
    def new(attrs = {}) = AccountModerationNote.new(attrs.to_h.symbolize_keys.merge(@conditions))
    def create(attrs = {}) = AccountModerationNote.create(@conditions.merge(attrs))
    def create!(attrs = {}) = AccountModerationNote.create!(@conditions.merge(attrs))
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
      return instantiate(row_attributes(row)) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find AccountModerationNote with 'id'=#{id.inspect}"
    end

    def find_by(attributes)
      where(attributes).first
    end

    def where(conditions = nil)
      conditions = (conditions || {}).transform_keys(&:to_sym)
      parts = []
      binds = {}
      conditions.each do |key, value|
        case key
        when :id
          parts << :id
          binds[:id] = value.to_i
        when :account_id
          parts << :account_id
          binds[:account_id] = value.respond_to?(:id) ? value.id : value.to_i
        when :target_account_id
          parts << :target_account_id
          binds[:target_account_id] = value.respond_to?(:id) ? value.id : value.to_i
        else
          raise NotImplementedError, "unsupported AccountModerationNote filter #{key}"
        end
      end
      rows = parts.empty? ? read { |db| AccountModerationNoteQueries::Collection.call(db) } : read { |db| AccountModerationNoteQueries::Collection.variant(*parts).call(db, **binds) }
      Collection.new(rows.map { |row| instantiate(row_attributes(row)) }, conditions)
    end

    def chronological
      rows = read { |db| AccountModerationNoteQueries::Collection.variant(:chronological).call(db) }
      Collection.new(rows.map { |row| instantiate(row_attributes(row)) })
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

  class << self
    def row_attributes(row)
      h = row.to_h.transform_keys(&:to_s)
      h['attributes'].is_a?(Hash) ? h['attributes'] : h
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

  def account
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
