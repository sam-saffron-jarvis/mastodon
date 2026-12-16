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
  include ActiveModel::Dirty

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The int8 range the retired primary-key column accepted. `find` never
  # serialized out-of-range ids, so it reported RecordNotFound instead.
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

  attribute :id, :integer, limit: 8
  attribute :name, :string
  attribute :created_at, :datetime
  attribute :updated_at, :datetime
  attribute :featured_emoji_id, :integer, limit: 8

  validates :name, presence: true
  validate :name_is_unique

  class << self
    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Name can't be blank").
    def i18n_scope = :activerecord

    def alphabetic
      read { |db| CustomEmojiCategoryQueries::Alphabetic.call(db) }.map { |row| from_row(row) }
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

    def lookup(id)
      cast_id = ID_TYPE.cast(id)
      return unless cast_id && ID_RANGE.cover?(cast_id)

      row = read { |db| CustomEmojiCategoryQueries::Find.call(db, id: cast_id) }
      row && from_row(row)
    end

    def named(name)
      row = read { |db| CustomEmojiCategoryQueries::FindByName.call(db, name:) }
      row && from_row(row)
    end

    def find_or_create_named(name)
      named(name) || create(name:)
    rescue Mastodon::Persistence::RecordNotUnique => e
      recover_name_conflict(name, e)
    end

    def find_or_create_named!(name)
      named(name) || create!(name:)
    rescue Mastodon::Persistence::RecordNotUnique => e
      recover_name_conflict(name, e)
    end

    def create(attributes = nil, &block)
      build(attributes, &block).tap(&:save)
    end

    def create!(attributes = nil, &block)
      build(attributes, &block).tap(&:save!)
    end

    def from_row(row)
      new(row.to_h).tap { |category| category.send(:mark_persisted) }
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

    def recover_name_conflict(category_name, error)
      violation = error.cause
      raise error unless violation.is_a?(PG::UniqueViolation)
      raise error unless violation.result&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == 'index_custom_emoji_categories_on_name'

      # save already uses requires_new. Its transaction has rolled back;
      # recover on the caller's connection without creating another savepoint.
      # The ordinary unique index does not conflict on NULL names.
      raise error if category_name.nil?

      row = ApplicationRecord.with_connection(prevent_permanent_checkout: true) do |connection|
        query = connection.transaction_open? ? CustomEmojiCategoryQueries::LockByName : CustomEmojiCategoryQueries::FindByName
        read { |db| query.call(db, name: category_name) }
      end
      return from_row(row) if row

      message = "Couldn't find #{name} with [WHERE \"custom_emoji_categories\".\"name\" = $1]"
      raise Mastodon::Persistence::RecordNotFound.new(message, name, 'id')
    end

    def build(attributes, &block)
      record = new(attributes)
      block&.call(record)
      record
    end

    def find_one(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}")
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
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end

    def write(&block)
      Mastodon::Persistence.with_pg_errors do
        Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
          yield(db)
        end
      end
    end
  end

  def save(validate: true)
    # An unchanged persisted category still needs presence validation, but
    # it has no unique-name probe or write to protect with a savepoint.
    return !validate || valid? if persisted? && !changed?

    # The savepoint protects the surrounding transaction if the category's
    # unique index rejects an insert after name validation.
    self.class.send(:write) do |db|
      raise Mastodon::Persistence::Rollback if validate && !valid?

      persisted? ? update_record(db) : insert_record(db)
    end == true
  end

  def save!(**)
    raise Mastodon::Persistence::RecordInvalid, self unless save(**)

    true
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
    @persisted = false
    @destroyed = true
    clear_changes_information
    self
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

    assign_attributes(row.to_h)
    mark_persisted
    errors.clear
    self
  end

  def persisted? = @persisted == true
  def new_record? = !persisted? && !destroyed?
  def destroyed? = @destroyed == true

  # Set the inverse on a previously uncategorized emoji without saving it.
  # Only the featured foreign key is persisted when saving this category.
  def featured_emoji=(record)
    self.featured_emoji_id = record&.id
    record.category = self if record.respond_to?(:category) && record.category_id.nil?
  end

  def ==(other)
    return true if equal?(other)

    other.is_a?(self.class) && id.present? && id == other.id
  end
  alias eql? ==

  def hash
    [self.class, id].hash
  end

  private

  def insert_record(db)
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    binds = { created_at: created_at.floor(6), featured_emoji_id:, name:, updated_at: updated_at.floor(6) }
    query = CustomEmojiCategoryQueries::Insert
    if id.present?
      query = CustomEmojiCategoryQueries::InsertWithId
      binds[:id] = id
    end
    assign_attributes(query.call(db, **binds).to_h)
    mark_persisted
    true
  end

  def update_record(db)
    dirty = changed.map(&:to_sym)
    return true if dirty.empty?

    primary_key = attribute_was(:id)
    self.updated_at = Time.current.floor(6) unless dirty.include?(:updated_at)
    columns = dirty - [:updated_at]
    binds = columns.index_with { |column| public_send(column) }
    binds[:created_at] = created_at&.floor(6) if binds.key?(:created_at)
    query = columns.empty? ? CustomEmojiCategoryQueries::Update : CustomEmojiCategoryQueries::Update.variant(*columns)
    row = query.call(db, id: primary_key, updated_at: updated_at&.floor(6), **binds)
    assign_attributes(row.to_h) if row
    clear_changes_information
    true
  end

  def mark_persisted
    @persisted = true
    @destroyed = false
    clear_changes_information
  end

  # Stock skips the uniqueness SELECT when a persisted name did not change.
  def name_is_unique
    return if name.blank?
    return if persisted? && !attribute_changed?(:name)

    taken = self.class.send(:read) do |db|
      if persisted?
        CustomEmojiCategoryQueries::UniquenessExcept.call(db, name:, id:)
      else
        CustomEmojiCategoryQueries::Uniqueness.call(db, name:)
      end
    end
    errors.add(:name, :taken, value: name) if taken
  end
end
