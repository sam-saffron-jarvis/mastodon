# frozen_string_literal: true

# == Schema Information
#
# Table name: account_warning_presets
#
#  id              :bigint(8)        not null, primary key
#  action_category :string           default("all_actions"), not null
#  text            :text             default(""), not null
#  title           :string           default(""), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#

# Replacement for the retired AccountWarningPreset ActiveRecord model. It is
# the same form object the admin controllers and views already used, but every
# read and write is a named statement in AccountWarningPresetQueries.
class AccountWarningPreset
  include ActiveModel::Model
  include ActiveModel::Attributes

  ACTIONS = (Admin::AccountAction::TYPES + ['all_actions']).freeze

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The int8 range the retired primary-key column accepted. `find` never
  # serialized out-of-range ids, so it reported RecordNotFound instead.
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

  ATTRIBUTE_NAMES = %w(id created_at text title updated_at action_category).freeze

  DEFAULT_ATTRIBUTES = {
    'id' => nil,
    'created_at' => nil,
    'text' => '',
    'title' => '',
    'updated_at' => nil,
    'action_category' => 'all_actions',
  }.freeze

  # Rails wraps these PostgreSQL failures in ActiveRecord errors; qsql passes
  # them through, so the translated class keeps controller/error behaviour and
  # the stock exception class-prefixed message.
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

  # Column declaration order follows the retired table so #attributes keeps
  # the same shape for form and presenter callers.
  attribute :id, :integer, limit: 8
  attribute :created_at, :datetime
  attribute :text, ActiveModel::Type::String.new, default: ''
  attribute :title, :string, default: ''
  attribute :updated_at, :datetime
  attribute :action_category, :string, default: 'all_actions'

  validates :text, presence: true
  validates :action_category, inclusion: { in: ACTIONS }

  def initialize(attributes = nil)
    @new_record = true
    @destroyed = false
    super(attributes || {})
  end

  # The retired model returned a lazy ActiveRecord::Relation. Keep the same
  # load timing for callers that build the records they compare against, while
  # exposing only the collection methods these admin surfaces use.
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

  class << self
    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Text can't be blank").
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    # The retired model had no default order. A lazy value collection keeps
    # the stock relation's load timing for the admin views and form.
    def all
      Collection.new do
        read { |db| AccountWarningPresetQueries::All.call(db) }.map { |row| from_row(row) }
      end
    end

    # The retired `alphabetic` scope: title, then text, with PostgreSQL's
    # default collation and no additional tie breaker.
    def alphabetic
      Collection.new do
        read { |db| AccountWarningPresetQueries::Alphabetic.call(db) }.map { |row| from_row(row) }
      end
    end

    def count
      read { |db| AccountWarningPresetQueries::Count.call(db) }
    end

    # Preserve ActiveRecord's single-id, array and multiple-id contracts,
    # including id casting and the exact RecordNotFound messages.
    def find(*ids)
      expects_array = ids.first.is_a?(Array)
      ids = ids.first if expects_array
      return [] if expects_array && ids.empty?

      ids = ids.compact.uniq

      case ids.size
      when 0
        raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} without an ID"
      when 1
        result = find_one(ids.first)
        expects_array ? [result] : result
      else
        find_some(ids)
      end
    end

    def from_row(row)
      record = new(
        id: row.id,
        created_at: row.created_at,
        text: row.text,
        title: row.title,
        updated_at: row.updated_at,
        action_category: row.action_category
      )
      record.send(:mark_persisted)
      record
    end

    private

    def find_one(id)
      cast_id = ID_TYPE.cast(id)
      row = (read { |db| AccountWarningPresetQueries::Find.call(db, id: cast_id) } if cast_id && ID_RANGE.cover?(cast_id))
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ID_TYPE.cast(id) }
      in_range = cast_ids.select { |id| id && ID_RANGE.cover?(id) }
      rows = if in_range.empty?
               []
             else
               read { |db| AccountWarningPresetQueries::FindMany.call(db, ids: in_range) }
             end

      return rows.map { |row| from_row(row) } if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  def save
    return false unless valid?

    persisted? ? update_record : insert_record
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def update(attributes)
    assign_attributes(attributes)
    save
  end

  def update!(attributes)
    assign_attributes(attributes)
    save!
  end

  # The retired model's `destroy!` only raised when a callback aborted the
  # destroy. This table has no callbacks, and a missing row is a no-op.
  def destroy!
    unless persisted?
      @destroyed = true
      return self
    end

    self.class.send(:write) { |db| AccountWarningPresetQueries::Delete.call(db, id: id) }
    @destroyed = true
    reset_changes
    self
  end

  def destroy
    destroy!
  end

  def reload
    if id.nil?
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"account_warning_presets\".\"id\" IS NULL]"
    end

    row = self.class.send(:read) { |db| AccountWarningPresetQueries::Find.call(db, id: id) }
    unless row
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"account_warning_presets\".\"id\" = $1]"
    end

    assign_row(row)
    @new_record = false
    @destroyed = false
    errors.clear
    reset_changes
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

  # ActiveRecord's URL contract keys off the id, not persisted?.
  def to_param
    id&.to_s
  end

  def action_category?
    action_category.present?
  end

  # SimpleForm asks whether a form object has an attribute before it consults
  # the declared type. ActiveModel::Attributes supplies the type lookup but not
  # this predicate, and without it simple_form renders the text column as an
  # <input> instead of the stock <textarea>.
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

  # Form and policy code only needs these; keep the public change readers for
  # parity with the retired form object.
  def changed?
    changes.any?
  end

  def changes
    baseline = @original_attributes || DEFAULT_ATTRIBUTES

    current_attributes.each_with_object({}) do |(name, value), changed|
      before = baseline[name]
      # Active Record's dirty baseline for an assigned primary key on a new
      # record is 0, while a new record that never had an id is unchanged.
      before = 0 if name == 'id' && before.nil? && !value.nil?
      changed[name] = [before, value] unless before == value
    end
  end

  private

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    row = self.class.send(:write) do |db|
      if id.present?
        AccountWarningPresetQueries::InsertWithId.call(
          db,
          id: id,
          title: title,
          text: text,
          action_category: action_category,
          created_at: created_at&.floor(6),
          updated_at: updated_at&.floor(6)
        )
      else
        AccountWarningPresetQueries::Insert.call(
          db,
          title: title,
          text: text,
          action_category: action_category,
          created_at: created_at&.floor(6),
          updated_at: updated_at&.floor(6)
        )
      end
    end

    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    @id_in_database = id
    @new_record = false
    @destroyed = false
    reset_changes
    true
  end

  def update_record
    dirty = changes.keys.map(&:to_sym)
    return true if dirty.empty?

    self.updated_at = Time.current.floor(6) unless dirty.include?(:updated_at)
    columns = dirty - [:updated_at]
    binds = columns.index_with { |column| public_send(column) }
    binds[:created_at] = created_at&.floor(6) if binds.key?(:created_at)
    row = self.class.send(:write) do |db|
      AccountWarningPresetQueries::Update.variant(*columns).call(
        db, id_in_database: @id_in_database || id, updated_at: updated_at&.floor(6), **binds
      )
    end
    self.id = row&.id || id
    @id_in_database = id
    self.updated_at = row&.updated_at || updated_at
    reset_changes
    true
  end

  def assign_row(row)
    self.id = row.id
    @id_in_database = id
    self.created_at = row.created_at
    self.text = row.text
    self.title = row.title
    self.updated_at = row.updated_at
    self.action_category = row.action_category
  end

  def mark_persisted
    @id_in_database = id
    @new_record = false
    @destroyed = false
    reset_changes
  end

  def reset_changes
    @original_attributes = current_attributes
  end

  def current_attributes
    ATTRIBUTE_NAMES.index_with { |name| public_send(name) }
  end
end
