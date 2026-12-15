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

    def all
      Collection.new
    end

    def where(attributes = nil, **keywords)
      Collection.new.tap { |c| c.apply_where((attributes || {}).merge(keywords)) }
    end

    def eager_load(*)
      all
    end
    alias includes eager_load
    alias preload eager_load

    def find(id)
      cast = cast_id(id)
      row = (read { |db| BulkImportRowQueries::Find.call(db, id: cast) } if cast)
      return from_row(row) if row

      raise Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImportRow with 'id'=#{id.inspect}"
    end

    def find_by(attributes = nil, **keywords)
      where((attributes || {}).merge(keywords)).first
    end

    def exists?(id)
      cast = cast_id(id)
      cast ? !read { |db| BulkImportRowQueries::Exists.call(db, id: cast) }.nil? : false
    end

    def count
      all.count
    end

    def insert_all(rows)
      now = Time.current.floor(6)
      inserted = Array(rows).map do |attrs|
        attrs = attrs.to_h.symbolize_keys
        row = read do |db|
          BulkImportRowQueries::Insert.call(
            db,
            data: JSON.generate(attrs[:data]),
            created_at: attrs[:created_at] || now,
            updated_at: attrs[:updated_at] || now,
            bulk_import_id: attrs[:bulk_import_id]
          )
        end
        from_row(row)
      end
      inserted
    end

    def insert_all!(rows)
      insert_all(rows)
    end
  end

  class Collection
    include Enumerable

    def initialize(filters = {})
      @filters = filters
      @loaded = nil
    end

    def apply_where(attributes)
      attrs = (attributes.respond_to?(:to_h) ? attributes.to_h : {}).symbolize_keys
      attrs.each do |key, value|
        case key
        when :bulk_import, :bulk_import_id
          @filters[:bulk_import_id] = value.respond_to?(:id) ? value.id : value
        when :id
          if value.is_a?(Array)
            @filters[:ids] = value.map(&:to_i)
          else
            @filters[:id] = value
          end
        else
          raise ArgumentError, "Unsupported BulkImportRow condition: #{key}"
        end
      end
      @loaded = nil
      self
    end

    def where(attributes = nil, **keywords)
      apply_where((attributes || {}).merge(keywords))
    end

    def includes(*)
      self
    end

    def to_a
      @loaded ||= begin
        if @filters.key?(:ids)
          @filters[:ids].map do |id|
            row = BulkImportRow.read { |db| BulkImportRowQueries::Find.call(db, id: id) }
            row && BulkImportRow.from_row(row)
          end.compact
        elsif @filters.key?(:id)
          row = @filters[:id].nil? ? nil : BulkImportRow.read { |db| BulkImportRowQueries::Find.call(db, id: @filters[:id].to_i) }
          row ? [BulkImportRow.from_row(row)] : []
        else
          rows = BulkImportRow.read do |db|
            BulkImportRowQueries::Rows.call(
              db, bulk_import_id: @filters[:bulk_import_id]&.to_i,
                  id: nil, limit: 100_000, offset: 0
            )
          end
          rows.map { |row| BulkImportRow.from_row(row) }
        end
      end
    end
    alias to_ary to_a

    def each(&block) = block ? to_a.each(&block) : to_a.each
    def empty? = to_a.empty?
    def any?(&block) = block ? to_a.any?(&block) : to_a.any?
    def size = to_a.size
    alias length size
    def count(*args, &block) = args.empty? && !block ? to_a.size : to_a.count(*args, &block)
    def first = to_a.first
    def last = to_a.last
    def map(&block) = to_a.map(&block)
    def reject(&block) = to_a.reject(&block)
    def select(&block) = to_a.select(&block)
    def index_by(&block) = to_a.index_by(&block)
    def find_each(&block) = to_a.each(&block)
    def find_in_batches(batch_size: 1000)
      return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

      to_a.each_slice(batch_size) { |batch| yield batch }
    end
    def in_batches(of: 1000)
      return self unless block_given?

      to_a.each_slice(of) { |slice| yield self.class.new.loaded(slice) }
      self
    end
    def pick(column) = pluck(column).first
    def pluck(*columns)
      values = to_a.map { |record| columns.map { |column| record.public_send(column) } }
      columns.size == 1 ? values.map(&:first) : values
    end
    def find(id)
      where(id: id).first || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find BulkImportRow with 'id'=#{id.inspect}")
    end
    def find_by(attributes = nil, **keywords) = where((attributes || {}).merge(keywords)).first
    def create(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      attrs[:bulk_import_id] ||= @filters[:bulk_import_id]
      record = BulkImportRow.new(attrs)
      record.save
      record
    end
    def create!(attributes = nil, **kwargs)
      attrs = (attributes || {}).merge(kwargs).to_h.symbolize_keys
      attrs[:bulk_import_id] ||= @filters[:bulk_import_id]
      record = BulkImportRow.new(attrs)
      record.save!
      record
    end
    def delete_all
      BulkImportRow.write { |db| BulkImportRowQueries::DeleteWhere.call(db, **delete_binds) }
      @loaded = []
      self
    end
    def destroy_all
      to_a.each(&:destroy)
      self
    end
    def loaded(rows)
      @loaded = rows
      self
    end
    def ==(other) = to_a == (other.respond_to?(:to_a) ? other.to_a : other)
    alias eql? ==
    def hash = to_a.hash
    def inspect = to_a.inspect

    private

    def delete_binds
      {
        bulk_import_id: @filters[:bulk_import_id]&.to_i,
        id: @filters[:id]&.to_i,
      }
    end
  end

  attr_writer :bulk_import

  def bulk_import
    return @bulk_import if defined?(@bulk_import) && @bulk_import
    return nil if bulk_import_id.nil?

    @bulk_import = BulkImport.find_by(id: bulk_import_id)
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
