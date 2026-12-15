# frozen_string_literal: true

# == Schema Information
#
# Table name: bulk_import_rows
#
#  id             :bigint(8)        not null, primary key
#  data           :jsonb
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  bulk_import_id :bigint(8)        not null
#
class BulkImportRow
  include StatusGraph::Record

  I = ActiveModel::Type::Integer.new(limit: 8)
  T = StatusGraph::Record::TimeType.new

  class JsonValueType < ActiveModel::Type::Value
    def cast(value)
      return value unless value.is_a?(String)

      JSON.parse(value)
    rescue JSON::ParserError
      value
    end
  end

  attribute :id, I
  attribute :data, JsonValueType.new
  attribute :created_at, T
  attribute :updated_at, T
  attribute :bulk_import_id, I

  class << self
    def table_name = 'bulk_import_rows'
    def primary_key = 'id'
    def column_names = %w(id data created_at updated_at bulk_import_id)
    def ignored_columns = []
    def connection_pool = ApplicationRecord.connection_pool
    def current_scope = nil
    def global_current_scope = nil
    def default_scopes? = false
    def reflect_on_association(_name) = nil

    def instantiate(attributes = {})
      record = new(attributes || {})
      record.send(:mark_persisted)
      record
    end

    def from_row(row)
      instantiate(
        id: row.id, data: row.data, created_at: row.created_at,
        updated_at: row.updated_at, bulk_import_id: row.bulk_import_id
      )
    end

    def for_import(bulk_import_id)
      return [] unless bulk_import_id

      read { |db| BulkImportRowQueries::ForImport.call(db, bulk_import_id:) }.map { |row| from_row(row) }
    end

    def count_for_import(bulk_import_id)
      return 0 unless bulk_import_id

      read { |db| BulkImportRowQueries::CountForImport.call(db, bulk_import_id:) }
    end

    def delete_for_import(bulk_import_id)
      return unless bulk_import_id

      write { |db| BulkImportRowQueries::DeleteWhere.call(db, bulk_import_id:) }
    end

    def lookup(id)
      cast = cast_id(id)
      row = read { |db| BulkImportRowQueries::Find.call(db, id: cast) } if cast
      from_row(row) if row
    end

    def find(id)
      lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImportRow with 'id'=#{id.inspect}")
    end

    def import_id_for(id)
      cast = cast_id(id)
      read { |db| BulkImportRowQueries::ImportIdForRow.call(db, id: cast) } if cast
    end

    def exists?(id)
      cast = cast_id(id)
      cast ? !read { |db| BulkImportRowQueries::Exists.call(db, id: cast) }.nil? : false
    end

    def store_for_import(bulk_import_id, rows, now: Time.current.floor(6))
      read do |db|
        rows.map do |data|
          row = BulkImportRowQueries::Insert.call(db, data: JSON.generate(data), created_at: now, updated_at: now, bulk_import_id:)
          from_row(row)
        end
      end
    end
  end

  attr_writer :bulk_import

  def bulk_import
    return @bulk_import if defined?(@bulk_import) && @bulk_import
    return nil if bulk_import_id.nil?

    @bulk_import = BulkImport.lookup(bulk_import_id)
  end

  def bulk_import=(value)
    @bulk_import = value
    self.bulk_import_id = value&.id
  end

  def save(validate: true)
    if defined?(@bulk_import) && @bulk_import && @bulk_import.respond_to?(:new_record?) && @bulk_import.new_record?
      @bulk_import.save!
    end
    self.bulk_import_id ||= @bulk_import&.id
    return false if validate && !valid?

    now = Time.current.floor(6)
    self.created_at ||= now
    self.updated_at = now
    row = self.class.write do |db|
      BulkImportRowQueries::Insert.call(
        db, data: JSON.generate(data), created_at: created_at,
            updated_at: updated_at, bulk_import_id: bulk_import_id
      )
    end
    assign_row(row)
    mark_persisted
    self
  end

  def save!
    raise Mastodon::Persistence::RecordInvalid, self unless save

    true
  end

  def destroy
    if persisted?
      self.class.write { |db| BulkImportRowQueries::Delete.call(db, id: id) }
    end
    mark_destroyed
    self
  end

  def destroy!
    destroy
  end

  private

  def assign_row(row)
    self.id = row.id
    self.data = row.data
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self.bulk_import_id = row.bulk_import_id
  end
end
