# frozen_string_literal: true

module Follow::NativeInsert
  extend ActiveSupport::Concern

  module InsertValues
    attr_accessor :on_native_insert
  end

  COLUMNS = %w(account_id created_at languages notify show_reblogs target_account_id updated_at uri).freeze
  private_constant :COLUMNS, :InsertValues

  attr_writer :on_native_insert

  class_methods do
    def _insert_record(connection, values, returning)
      return super unless values.is_a?(InsertValues) && returning == ['id'] && connection.transaction_open?
      return super unless connection_pool.active_connection.equal?(connection) && !connection.preventing_writes?
      return super unless table_name == 'follows' && values.keys.sort == COLUMNS && ActiveRecord.default_timezone == :utc

      # Use the cast array, not Active Record's adapter-specific array wrapper.
      languages = values.fetch('languages').value
      return super unless languages.nil? || (languages.is_a?(Array) && languages.all? { |language| bindable_text?(language) })
      return super unless bindable_text?(values.fetch('uri').value)

      binds = COLUMNS.index_with do |column|
        column == 'languages' ? languages : values.fetch(column).value_for_database
      end.symbolize_keys
      # Match Rails' truncation rather than PostgreSQL's rounding of text binds.
      %i(created_at updated_at).each { |column| binds[column] = binds[column]&.getutc&.floor(6) }

      id = insert_follow(connection, binds)
      values.on_native_insert.call
      [id]
    end

    private

    def bindable_text?(value)
      value.is_a?(String) && value.valid_encoding? && !value.include?("\0")
    end

    def insert_follow(connection, binds)
      # Rails owns the create-or-find transaction and its callbacks. Borrow that
      # lease only for the INSERT; in particular, do not swallow a unique error.
      statement = NativeGraphWriteQueries::InsertFollow.variant
      connection.mark_transaction_written
      connection_pool.with_connection(prevent_permanent_checkout: true) do
        Qsql.source.with(connection_owner: ApplicationRecord) { |db| statement.call(db, **binds) }
      end
    rescue PG::Error, Mastodon::Persistence::ReadOnlyError => e
      # Qsql wraps a server-side read-only error; map it as the stock INSERT
      # would. Keep an adapter-side write prevention error as-is.
      error = e.is_a?(Mastodon::Persistence::ReadOnlyError) ? e.cause : e
      raise unless error.is_a?(PG::Error)

      raise connection.send(:translate_exception_class, error, statement.sql, [])
    end
  end

  private

  def attributes_with_values(attribute_names)
    super.tap do |values|
      next unless @on_native_insert && instance_of?(Follow) && new_record?

      values.extend(InsertValues).on_native_insert = @on_native_insert
    end
  end
end
