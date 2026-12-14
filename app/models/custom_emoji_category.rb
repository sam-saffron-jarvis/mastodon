# frozen_string_literal: true

# == Schema Information
#
# Table name: custom_emoji_categories
#
#  id                :bigint(8)        not null, primary key
#  name              :string
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  featured_emoji_id :bigint(8)
#

# Replacement for the retired CustomEmojiCategory ActiveRecord model. It keeps
# the admin form/select, CLI, serializer and API hydration contracts; every read
# and write is a named statement in CustomEmojiCategoryQueries.
class CustomEmojiCategory
  include ActiveModel::Model
  include ActiveModel::Attributes

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The int8 range the retired primary-key column accepted. `find` never
  # serialized out-of-range ids, so it reported RecordNotFound instead.
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

  # Column declaration order follows the retired table so #attributes keeps the
  # same shape for form and presenter callers.
  ATTRIBUTE_NAMES = %w(id name created_at updated_at featured_emoji_id).freeze

  DEFAULT_ATTRIBUTES = {
    'id' => nil,
    'name' => nil,
    'created_at' => nil,
    'updated_at' => nil,
    'featured_emoji_id' => nil,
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

  attribute :id, :integer, limit: 8
  attribute :name, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :featured_emoji_id, :integer, limit: 8

  validates :name, presence: true
  validate :name_is_unique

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

    def all = self

    def count(*args, &block)
      return @loader.call.count(*args, &block) if args.any? || block

      # The retired relation's #count issued a fresh COUNT even after the
      # collection had been enumerated. The maintenance CLI spec samples the
      # same collection before and after a destructive fix.
      @loader.call.size
    end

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
    # ("Validation failed: Name can't be blank").
    def i18n_scope = :activerecord

    def model_name
      @model_name ||= ActiveModel::Name.new(self, nil, name)
    end

    def table_name = 'custom_emoji_categories'

    # The retired association's ordering join needs a table reference. This is
    # an Arel fragment, not an ActiveRecord model or association.
    def arel_table
      @arel_table ||= Arel::Table.new(:custom_emoji_categories)
    end

    # The retired model had no default order. A lazy value collection keeps the
    # stock relation's load timing for the admin views and CLI.
    def all
      Collection.new do
        read { |db| CustomEmojiCategoryQueries::All.call(db) }.map { |row| from_row(row) }
      end
    end

    # The retired `alphabetic` scope: name with PostgreSQL's default collation.
    def alphabetic
      Collection.new do
        read { |db| CustomEmojiCategoryQueries::Alphabetic.call(db) }.map { |row| from_row(row) }
      end
    end

    # The maintenance CLI spec and older callers used `where(name:)`. Keep a
    # small lazy equivalent rather than the whole ActiveRecord relation API.
    def where(attributes = {})
      attrs = attributes.to_h.symbolize_keys

      if attrs.keys == [:name]
        name = attrs[:name]
        Collection.new do
          rows = if name.nil?
                   read { |db| CustomEmojiCategoryQueries::ByNullName.call(db) }
                 else
                   read { |db| CustomEmojiCategoryQueries::ByName.call(db, name: name) }
                 end
          rows.map { |row| from_row(row) }
        end
      elsif attrs.keys == [:id]
        id = ID_TYPE.cast(attrs[:id])
        Collection.new do
          rows = if id && ID_RANGE.cover?(id)
                   read { |db| CustomEmojiCategoryQueries::ById.call(db, id: id) }
                 else
                   []
                 end
          rows.map { |row| from_row(row) }
        end
      else
        raise ArgumentError, "Unsupported CustomEmojiCategory condition: #{attributes.inspect}"
      end
    end

    def count
      read { |db| CustomEmojiCategoryQueries::Count.call(db) }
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

    def find_by(attributes)
      attrs = attributes.to_h.symbolize_keys

      if attrs.keys == [:name]
        name = attrs[:name]
        row = if name.nil?
                read { |db| CustomEmojiCategoryQueries::FindByNullName.call(db) }
              else
                read { |db| CustomEmojiCategoryQueries::FindByName.call(db, name: name) }
              end
        row && from_row(row)
      elsif attrs.keys == [:id]
        id = ID_TYPE.cast(attrs[:id])
        return nil unless id && ID_RANGE.cover?(id)

        row = read { |db| CustomEmojiCategoryQueries::Find.call(db, id: id) }
        row && from_row(row)
      else
        raise ArgumentError, "Unsupported CustomEmojiCategory condition: #{attributes.inspect}"
      end
    end

    def find_by!(attributes)
      find_by(attributes) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find #{name}")
    end

    def find_or_create_by(attributes, &block)
      find_by(attributes) || create(attributes, &block)
    rescue Mastodon::Persistence::RecordNotUnique => e
      recover_name_conflict(attributes, e)
    end

    def find_or_create_by!(attributes, &block)
      find_by(attributes) || create!(attributes, &block)
    rescue Mastodon::Persistence::RecordNotUnique => e
      recover_name_conflict(attributes, e)
    end

    def create(attributes = nil, &block)
      build(attributes, &block).tap(&:save)
    end

    def create!(attributes = nil, &block)
      build(attributes, &block).tap(&:save!)
    end

    def from_row(row)
      record = new(
        id: row.id,
        name: row.name,
        created_at: row.created_at,
        updated_at: row.updated_at,
        featured_emoji_id: row.featured_emoji_id
      )
      record.send(:mark_persisted)
      record
    end

    # Preload category rows for the stock API's `includes(:category)` shape.
    # Every emoji receives the same category instance or nil, and its loaded
    # flag is set even for a nil foreign key, exactly as the association was.
    def preload(emojis, source: nil)
      by_id = if source
                source.index_by(&:id)
              else
                ids = emojis.filter_map(&:category_id).uniq
                if ids.empty?
                  {}
                else
                  read { |db| CustomEmojiCategoryQueries::FindMany.call(db, ids: ids) }
                    .to_h { |row| [row.id, from_row(row)] }
                end
              end
      emojis.each { |emoji| emoji.preload_category(by_id[emoji.category_id]) }
    end

    private

    def recover_name_conflict(attributes, error)
      attrs = attributes.to_h.symbolize_keys
      violation = error.cause
      raise error unless attrs.keys == [:name] && violation.is_a?(PG::UniqueViolation)
      raise error unless violation.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == 'index_custom_emoji_categories_on_name'

      # save already uses requires_new. Its transaction has rolled back;
      # recover on the caller's connection without creating another savepoint.
      category_name = attrs.fetch(:name)
      row = ApplicationRecord.with_connection(prevent_permanent_checkout: true) do |connection|
        locked = connection.transaction_open?
        read do |db|
          if category_name.nil?
            query = locked ? CustomEmojiCategoryQueries::LockByNullName : CustomEmojiCategoryQueries::FindByNullName
            query.call(db)
          else
            query = locked ? CustomEmojiCategoryQueries::LockByName : CustomEmojiCategoryQueries::FindByName
            query.call(db, name: category_name)
          end
        end
      end
      return from_row(row) if row

      predicate = category_name.nil? ? 'IS NULL' : '= $1'
      message = "Couldn't find #{name} with [WHERE \"custom_emoji_categories\".\"name\" #{predicate}]"
      raise Mastodon::Persistence::RecordNotFound.new(message, name, 'id')
    end

    def build(attributes, &block)
      record = new(attributes)
      block&.call(record)
      record
    end

    def find_one(id)
      cast_id = ID_TYPE.cast(id)
      row = (read { |db| CustomEmojiCategoryQueries::Find.call(db, id: cast_id) } if cast_id && ID_RANGE.cover?(cast_id))
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ID_TYPE.cast(id) }
      in_range = cast_ids.select { |id| id && ID_RANGE.cover?(id) }
      rows = if in_range.empty?
               []
             else
               read { |db| CustomEmojiCategoryQueries::FindMany.call(db, ids: in_range) }
             end

      return order_rows(rows, cast_ids) if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end

    def order_rows(rows, ids)
      by_id = rows.to_h { |row| [row.id, from_row(row)] }
      ids.filter_map { |id| by_id[id] }
    end

    def read(&block)
      translate_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      translate_errors do
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
          yield(db)
        end
      end
    end

    def translate_errors
      yield
    rescue PG::Error => e
      target = PG_ERRORS.find { |pg_class, _| e.is_a?(pg_class) }&.last
      raise unless target

      raise target, "#{e.class}: #{e.message}"
    end
  end

  def save(**options)
    validate = options.fetch(:validate, true)
    result = false

    self.class.send(:write) do |db|
      if validate
        @validation_db = db
        begin
          unless valid?
            result = false
            raise Mastodon::Persistence::Rollback
          end
        ensure
          @validation_db = nil
        end
      end

      result = persisted? ? update_record(db) : insert_record(db)
    end

    result
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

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
    return self unless persisted?

    self.class.send(:write) { |db| CustomEmojiCategoryQueries::Delete.call(db, id: id) }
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
            "Couldn't find #{self.class.name} with [WHERE \"custom_emoji_categories\".\"id\" IS NULL]"
    end

    row = self.class.send(:read) { |db| CustomEmojiCategoryQueries::Find.call(db, id: id) }
    unless row
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"custom_emoji_categories\".\"id\" = $1]"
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

  # The retired belongs_to read: a missing row is nil, never a raise.
  def featured_emoji
    return @featured_emoji if defined?(@featured_emoji)

    @featured_emoji = featured_emoji_id && CustomEmoji.find_by(id: featured_emoji_id)
  end

  # The retired belongs_to writer kept the assigned target in memory and set
  # the inverse category on the emoji when it had no category yet. Only the
  # foreign-key column is persisted by save.
  def featured_emoji=(record)
    @featured_emoji = record
    self.featured_emoji_id = record&.id
    record.category = self if record.respond_to?(:category) && record.category_id.nil?
  end

  # The retired has_many, with `dependent: nil`: destroying the category never
  # nullifies or deletes its emoji rows.
  def emojis
    return CustomEmoji.none if id.nil?

    CustomEmoji.where(category_id: id)
  end

  # SimpleForm asks whether a form object has an attribute before it consults
  # the declared type.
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

  # The uniqueness validation needs the transaction's handle while save is
  # inside Qsql.source.transaction; outside it opens one cached read handle.
  def valid?(context = nil)
    if @validation_db
      super
    else
      self.class.send(:read) do |db|
        @validation_db = db
        begin
          super(context)
        ensure
          @validation_db = nil
        end
      end
    end
  end

  private

  def insert_record(db)
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    row = if id.present?
            CustomEmojiCategoryQueries::InsertWithId.call(
              db,
              id: id,
              created_at: created_at&.floor(6),
              featured_emoji_id: featured_emoji_id,
              name: name,
              updated_at: updated_at&.floor(6)
            )
          else
            CustomEmojiCategoryQueries::Insert.call(
              db,
              created_at: created_at&.floor(6),
              featured_emoji_id: featured_emoji_id,
              name: name,
              updated_at: updated_at&.floor(6)
            )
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

  def update_record(db)
    dirty = changes.keys.map(&:to_sym)
    return true if dirty.empty?

    self.updated_at = Time.current.floor(6) unless dirty.include?(:updated_at)
    columns = dirty - [:updated_at]
    binds = columns.index_with { |column| public_send(column) }
    binds[:created_at] = created_at&.floor(6) if binds.key?(:created_at)
    query = columns.empty? ? CustomEmojiCategoryQueries::Update : CustomEmojiCategoryQueries::Update.variant(*columns)
    row = query.call(
      db,
      id: @id_in_database || id,
      updated_at: updated_at&.floor(6),
      **binds
    )
    self.id = row&.id || id
    @id_in_database = id
    self.updated_at = row&.updated_at || updated_at
    reset_changes
    true
  end

  def assign_row(row)
    self.id = row.id
    @id_in_database = id
    self.name = row.name
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.featured_emoji_id = row.featured_emoji_id
    remove_instance_variable(:@featured_emoji) if defined?(@featured_emoji)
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

  # Stock skips the uniqueness SELECT when a persisted name did not change.
  def name_is_unique
    return if name.blank?
    return if persisted? && !changes.key?('name')

    db = @validation_db
    taken = if persisted?
              CustomEmojiCategoryQueries::UniquenessExcept.call(db, name: name, id: id)
            else
              CustomEmojiCategoryQueries::Uniqueness.call(db, name: name)
            end
    errors.add(:name, :taken, value: name) if taken
  end
end
