# frozen_string_literal: true

# == Schema Information
#
# Table name: bulk_imports
#
#  id                :bigint(8)        not null, primary key
#  finished_at       :datetime
#  imported_items    :integer          default(0), not null
#  likely_mismatched :boolean          default(FALSE), not null
#  missing_status    :boolean          default(FALSE), not null
#  original_filename :string           default(""), not null
#  overwrite         :boolean          default(FALSE), not null
#  processed_items   :integer          default(0), not null
#  state             :integer          not null
#  total_items       :integer          default(0), not null
#  type              :integer          not null
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#
class BulkImport
  include StatusGraph::Record

  ARCHIVE_PERIOD = 1.week
  CONFIRM_PERIOD = 10.minutes

  TYPES = {
    0 => 'following',
    1 => 'blocking',
    2 => 'muting',
    3 => 'domain_blocking',
    4 => 'bookmarks',
    5 => 'lists',
    6 => 'custom_filters',
  }.freeze
  TYPE_CODES = TYPES.invert.freeze

  STATES = {
    0 => 'unconfirmed',
    1 => 'scheduled',
    2 => 'in_progress',
    3 => 'finished',
  }.freeze
  STATE_CODES = STATES.invert.freeze

  I = ActiveModel::Type::Integer.new
  BI = ActiveModel::Type::Integer.new(limit: 8)
  S = ActiveModel::Type::String.new
  B = ActiveModel::Type::Boolean.new
  T = StatusGraph::Record::TimeType.new

  attribute :id, BI
  attribute :finished_at, T
  attribute :imported_items, I, default: 0
  attribute :likely_mismatched, B, default: false
  attribute :missing_status, B, default: false
  attribute :original_filename, S, default: ''
  attribute :overwrite, B, default: false
  attribute :processed_items, I, default: 0
  attribute :state, I
  attribute :total_items, I, default: 0
  attribute :type, I
  attribute :created_at, T
  attribute :updated_at, T
  attribute :account_id, BI

  validates :type, presence: true
  validate :validate_account

  class << self
    def table_name = 'bulk_imports'
    def primary_key = 'id'
    def column_names = %w(id finished_at imported_items likely_mismatched missing_status original_filename overwrite processed_items state total_items type created_at updated_at account_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def type_code(value) = TYPE_CODES[value.to_s]
    def state_code(value) = STATE_CODES[value.to_s]
    def state_name(code) = STATES[code]

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, finished_at: row.finished_at, imported_items: row.imported_items,
        likely_mismatched: row.likely_mismatched, missing_status: row.missing_status,
        original_filename: row.original_filename, overwrite: row.overwrite,
        processed_items: row.processed_items, state: row.state,
        total_items: row.total_items, type: row.type,
        created_at: row.created_at, updated_at: row.updated_at, account_id: row.account_id
      )
    end

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def order(id:)
      all.order(id: id)
    end

    def archival_completed
      Collection.new.tap { |c| c.older_than!(ARCHIVE_PERIOD.ago) }
    end

    def confirmation_missed
      Collection.new.tap do |c|
        c.apply_where(state: :unconfirmed)
        c.older_than!(CONFIRM_PERIOD.ago)
      end
    end

    def find(id)
      cast = cast_id(id)
      row = (read { |db| BulkImports::Queries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImport with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def find_by!(attributes = nil, **keywords)
      find_by(attributes, **keywords) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImport")
    end

    def exists?(id)
      key = cast_id(id)
      return false unless key

      read { |db| BulkImports::Queries::Exists.call(db, id: key) }
    end

    def count
      read { |db| BulkImports::Queries::Count.call(db) }
    end

    def create(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save
      record
    end

    def create!(attributes = nil, **kwargs)
      record = new(attributes, **kwargs)
      record.save!
      record
    end

    STATES.each_value do |name|
      define_method(:"state_#{name}") { where(state: name) }
    end

    def start_scheduled(id)
      key = cast_id(id)
      return unless key

      row = write do |db|
        BulkImports::Queries::StartScheduled.call(db, id: key, scheduled: state_code(:scheduled),
                                                  in_progress: state_code(:in_progress), now: Time.now.utc.floor(6))
      end
      from_row(row) if row
    end

    def progress!(bulk_import_id, row_id:, imported: false)
      query = imported ? BulkImports::Queries::ImportedRow : BulkImports::Queries::FailedRow
      write do |db|
        query.call(db, id: bulk_import_id, row_id: row_id, imported: imported ? 1 : 0,
                       in_progress: state_code(:in_progress), finished: state_code(:finished), now: Time.now.utc.floor(6))
      end
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @older_than = nil
      @limit = nil
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :account, :account_id
          @filters[:account_id] = BulkImport.cast_id(value.respond_to?(:id) ? value.id : value)
        when :state
          @filters[:state] = value.is_a?(Integer) ? value : BulkImport.state_code(value)
        when :type
          @filters[:type] = value.is_a?(Integer) ? value : BulkImport.type_code(value)
        when :id
          @filters[:id] = BulkImport.cast_id(value)
        else
          raise ArgumentError, "Unsupported BulkImport condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      dup.apply_where((attributes || {}).merge(keywords))
    end

    def older_than!(time)
      @older_than = time
      @loaded = nil
      self
    end

    def state_unconfirmed = where(state: :unconfirmed)
    def state_scheduled = where(state: :scheduled)
    def state_in_progress = where(state: :in_progress)
    def state_finished = where(state: :finished)

    def reorder(ordering = nil)
      return self if ordering.nil?

      direction = ordering.fetch(:id)
      raise ArgumentError, "Unsupported bulk import order: #{ordering.inspect}" unless ordering.keys == [:id] && %i(asc desc).include?(direction)

      dup.tap do |copy|
        copy.instance_variable_set(:@ascending, direction == :asc)
        copy.instance_variable_set(:@loaded, nil)
      end
    end
    alias order reorder

    def limit(value)
      dup.tap do |copy|
        copy.instance_variable_set(:@limit, value)
        copy.instance_variable_set(:@loaded, nil)
      end
    end

    def to_a
      return [] if @filters.value?(nil)

      @loaded ||= BulkImport.read do |db|
        BulkImports::Queries::Rows.call(db, **filter_binds, limit: @limit || 100_000, offset: 0, ascending: !!@ascending).map { |row| BulkImport.from_row(row) }
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def none? = empty?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def select(&block) = to_a.select(&block)
    def find_each(&block) = to_a.each(&block)
    def find(id)
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImport with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def create(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      record = build_import(attrs)
      record.save
      record
    end
    def create!(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      record = build_import(attrs)
      record.save!
      record
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def delete_all
      return self if @filters.value?(nil)
      raise ArgumentError, 'A bulk import deletion requires a scope' if @filters.empty? && @older_than.nil?

      BulkImport.write { |db| BulkImports::Queries::DeleteWhere.call(db, **filter_binds) }
      @loaded = []
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def build_import(attributes)
      return BulkImport.new(attributes) unless @filters.key?(:account_id)

      # A scoped builder cannot attach an import to an account other than the
      # one whose history was selected.
      account_id = @filters[:account_id]
      BulkImport.new(attributes.except(:account).merge(account_id:))
    end

    def filter_binds
      {
        account_id: @filters[:account_id]&.to_i,
        id: @filters[:id]&.to_i,
        state: @filters[:state],
        type: @filters[:type],
        older_than: @older_than,
      }
    end

    def dup
      copy = self.class.new(@filters.dup)
      copy.instance_variable_set(:@older_than, @older_than)
      copy.instance_variable_set(:@limit, @limit)
      copy.instance_variable_set(:@ascending, @ascending)
      copy
    end
  end

  attr_writer :account

  def initialize(attributes = nil, **kwargs)
    attrs = {}
    (attributes || {}).to_h.each { |key, value| attrs[key.to_s] = value }
    kwargs.each { |key, value| attrs[key.to_s] = value }
    account = attrs.delete('account')
    state = attrs.delete('state')
    type = attrs.delete('type')
    super(attrs)
    self.account = account if account
    self.state = state unless state.nil?
    self.type = type unless type.nil?
  end

  # Enumerable#pluck goes through [] rather than the named readers.
  def [](name)
    case name.to_s
    when 'state' then state
    when 'type' then type
    else super
    end
  end

  def type
    TYPES[@type_code]
  end

  def type=(value)
    @type_code = value.is_a?(Integer) ? value : TYPE_CODES[value.to_s]
  end

  def state
    STATES[@state_code]
  end

  def state=(value)
    @state_code = value.is_a?(Integer) ? value : STATE_CODES[value.to_s]
  end

  STATES.each_key do |code|
    define_method(:"state_#{STATES[code]}?") { @state_code == code }
  end

  TYPES.each_key do |code|
    define_method(:"#{TYPES[code]}?") { @type_code == code }
  end

  def account
    return @account if defined?(@account) && @account&.id == account_id
    return nil if account_id.nil?

    @account = Account.find_by(id: account_id)
  end

  def account=(value)
    @account = value
    self.account_id = value&.id
  end

  def rows
    BulkImportRow.where(bulk_import_id: id)
  end

  def finish_processing!(force: false)
    row = self.class.write do |db|
      BulkImports::Queries::FinishProcessing.call(db, id: id, in_progress: self.class.state_code(:in_progress),
                                                   finished: self.class.state_code(:finished), force: force, now: Time.now.utc.floor(6))
    end
    return false unless row

    assign_row(row)
    mark_persisted
    true
  end

  def failure_count
    processed_items - imported_items
  end

  def processing_complete?
    processed_items == total_items
  end

  def likely_mismatched?
    !!likely_mismatched
  end

  def missing_status?
    !!missing_status
  end

  def overwrite?
    !!overwrite
  end

  def save(validate: true)
    if defined?(@account) && @account && @account.respond_to?(:new_record?) && @account.new_record?
      @account.save!
    end
    self.account_id ||= @account&.id
    return false if validate && !valid?

    verify_identity! if persisted?
    @new_record ? insert_record : update_record
    true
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
    self
  end

  # Recheck owner and state in the write. A concurrent confirm or cancel
  # must not enqueue a second job or delete an already scheduled import.
  def schedule_for!(owner)
    changed = self.class.write do |db|
      BulkImports::Queries::Schedule.call(db, id:, account_id: owner.id, unconfirmed: STATE_CODES.fetch('unconfirmed'),
                                          scheduled: STATE_CODES.fetch('scheduled'), now: Time.now.utc)
    end
    raise Mastodon::Persistence::RecordNotFound unless changed == 1

    self.state = :scheduled
  end

  def cancel_for!(owner)
    changed = self.class.write do |db|
      BulkImports::Queries::Cancel.call(db, id:, account_id: owner.id, unconfirmed: STATE_CODES.fetch('unconfirmed'))
    end
    raise Mastodon::Persistence::RecordNotFound unless changed == 1

    mark_destroyed
  end

  def destroy
    if persisted?
      verify_identity!
      # bulk_import_rows has an ON DELETE CASCADE FK. Its cleanup shares the
      # same atomic, owner-scoped delete as the parent.
      self.class.write do |db, transaction|
        BulkImports::Queries::Delete.call(db, id:, account_id:)
        mark_destroyed
        transaction.after_rollback { @destroyed = false }
      end
    else
      mark_destroyed
    end
    self
  end

  def destroy!
    destroy
  end

  def reload
    row = self.class.read { |db| BulkImports::Queries::Find.call(db, id: id) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImport with 'id'=#{id.inspect}" unless row

    assign_row(row)
    @destroyed = false
    mark_persisted
    self
  end

  private

  def validate_account
    errors.add(:account, :required) unless account
  end

  def verify_identity!
    return unless changes.keys.intersect?(%w(id account_id))

    raise Mastodon::Persistence::RecordNotFound
  end

  def assign_row(row)
    self.id = row.id
    self.finished_at = row.finished_at
    self.imported_items = row.imported_items
    self.likely_mismatched = row.likely_mismatched
    self.missing_status = row.missing_status
    self.original_filename = row.original_filename
    self.overwrite = row.overwrite
    self.processed_items = row.processed_items
    self.state = row.state
    self.total_items = row.total_items
    self.type = row.type
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.account_id = row.account_id
  end

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      BulkImports::Queries::Insert.call(
        db,
        finished_at: finished_at, imported_items: imported_items || 0,
        likely_mismatched: !!likely_mismatched, missing_status: !!missing_status,
        original_filename: original_filename || '', overwrite: !!overwrite,
        processed_items: processed_items || 0, state: @state_code,
        total_items: total_items || 0, type: @type_code,
        created_at: created_at, updated_at: updated_at, account_id: account_id
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def update_record
    self.updated_at = Time.current.floor(6)
    row = self.class.write do |db|
      BulkImports::Queries::Update.call(
        db,
        id:, account_id:, finished_at: finished_at, imported_items: imported_items || 0,
        likely_mismatched: !!likely_mismatched, missing_status: !!missing_status,
        original_filename: original_filename || '', overwrite: !!overwrite,
        processed_items: processed_items || 0, state: @state_code,
        total_items: total_items || 0, type: @type_code, updated_at: updated_at
      )
    end
    raise Mastodon::Persistence::RecordNotFound unless row

    assign_row(row)
    mark_persisted
    self
  end
end
