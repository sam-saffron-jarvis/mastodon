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
  include ActiveModel::Dirty

  ACTIONS = (Admin::AccountAction::TYPES + ['all_actions']).freeze

  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  # The int8 range the retired primary-key column accepted. `find` never
  # serialized out-of-range ids, so it reported RecordNotFound instead.
  ID_RANGE = (-(1 << 63)..((1 << 63) - 1))

  # Column declaration order follows the retired table so #attributes keeps
  # the same shape for form and presenter callers.
  attribute :id, :integer, limit: 8
  attribute :created_at, :datetime
  attribute :text, :string, default: ''
  attribute :title, :string, default: ''
  attribute :updated_at, :datetime
  attribute :action_category, :string, default: 'all_actions'

  validates :text, presence: true
  validates :action_category, inclusion: { in: ACTIONS }

  class << self
    # Keep the ActiveRecord locale so RecordInvalid renders the stock text
    # ("Validation failed: Text can't be blank").
    def i18n_scope = :activerecord

    # Preserve the dropdown's existing database order (no explicit sorting).
    def for_moderation_form
      with_db { |db| AccountWarningPresetQueries::All.call(db) }
    end

    # PostgreSQL sorts by title, then text, using the database collation.
    def alphabetic
      with_db { |db| AccountWarningPresetQueries::Alphabetic.call(db) }.map { |row| from_row(row) }
    end

    def count
      with_db { |db| AccountWarningPresetQueries::Count.call(db) }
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

    def text_for_moderation!(id)
      lookup!(AccountWarningPresetQueries::Text, id)
    end

    private

    def from_row(row)
      new(row.to_h).tap { |preset| preset.send(:mark_persisted) }
    end

    def find_one(id)
      from_row(lookup!(AccountWarningPresetQueries::Find, id))
    end

    def lookup!(query, id)
      cast_id = ID_TYPE.cast(id)
      row = with_db { |db| query.call(db, id: cast_id) } if cast_id && ID_RANGE.cover?(cast_id)
      return row if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find #{name} with 'id'=#{id.inspect}"
    end

    def find_some(ids)
      cast_ids = ids.map { |id| ID_TYPE.cast(id) }
      in_range = cast_ids.select { |id| id && ID_RANGE.cover?(id) }
      rows = if in_range.empty?
               []
             else
               with_db { |db| AccountWarningPresetQueries::FindMany.call(db, ids: in_range) }
             end

      return rows.map { |row| from_row(row) } if rows.size == ids.size

      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find all #{name.pluralize} with 'id': (#{ids.map(&:inspect).join(', ')}) (found #{rows.size} results, but was looking for #{ids.size})."
    end

    def with_db(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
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

    self.class.send(:with_db) { |db| AccountWarningPresetQueries::Delete.call(db, id: id) }
    @destroyed = true
    clear_changes_information
    self
  end

  def reload
    if id.nil?
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"account_warning_presets\".\"id\" IS NULL]"
    end

    row = self.class.send(:with_db) { |db| AccountWarningPresetQueries::Find.call(db, id: id) }
    unless row
      raise Mastodon::Persistence::RecordNotFound,
            "Couldn't find #{self.class.name} with [WHERE \"account_warning_presets\".\"id\" = $1]"
    end

    assign_attributes(row.to_h)
    mark_persisted
    errors.clear
    self
  end

  def persisted? = !new_record? && !destroyed?
  def new_record? = !@stored
  def destroyed? = @destroyed == true

  def action_category?
    action_category.present?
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

  def insert_record
    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at ||= now

    binds = { title:, text:, action_category:, created_at: created_at.floor(6), updated_at: updated_at.floor(6) }
    query = AccountWarningPresetQueries::Insert
    if id.present?
      query = AccountWarningPresetQueries::InsertWithId
      binds[:id] = id
    end
    row = self.class.send(:with_db) { |db| query.call(db, **binds) }
    assign_attributes(row.to_h)
    mark_persisted
    true
  end

  def update_record
    dirty = changed.map(&:to_sym)
    return true if dirty.empty?

    primary_key = attribute_was(:id)
    self.updated_at = Time.current.floor(6) unless dirty.include?(:updated_at)
    columns = dirty - [:updated_at]
    binds = columns.index_with { |column| public_send(column) }
    binds[:created_at] = created_at&.floor(6) if binds.key?(:created_at)
    row = self.class.send(:with_db) do |db|
      AccountWarningPresetQueries::Update.variant(*columns).call(db, id_in_database: primary_key, updated_at: updated_at&.floor(6), **binds)
    end
    assign_attributes(row.to_h) if row
    clear_changes_information
    true
  end

  def mark_persisted
    @stored = true
    @destroyed = false
    clear_changes_information
  end
end
